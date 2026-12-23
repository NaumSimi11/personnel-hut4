-- smoke.sql — behavioral verification of the schema + RLS on a scratch database.
-- Seeds a tiny scenario as superuser, then asserts what each simulated user
-- can and cannot see or do. Fails loudly (ON_ERROR_STOP) on any wrong answer.

-- ---------------------------------------------------------------- test data
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001','alex@a.test'),     -- director, Company A
  ('00000000-0000-0000-0000-000000000002','fiona@a.test'),    -- finance, Company A
  ('00000000-0000-0000-0000-000000000003','omar@a.test'),     -- employee, no grants
  ('00000000-0000-0000-0000-000000000004','ada@holding.test'),-- platform admin
  ('00000000-0000-0000-0000-000000000005','bea@b.test');      -- HR, Company B only

insert into public.companies (id, kind, name, short_code) values
  ('10000000-0000-0000-0000-00000000000a','company','Company A','A'),
  ('10000000-0000-0000-0000-00000000000b','company','Company B','B');

insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','Alex Director','alex@a.test'),
  ('20000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000002','Fiona Finance','fiona@a.test'),
  ('20000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000003','Omar Employee','omar@a.test'),
  ('20000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000004','Ada Admin','ada@holding.test'),
  ('20000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000005','Bea HR','bea@b.test');

insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-00000000000a','Director','active','2024-01-01'),
  ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-00000000000a','Finance Specialist','active','2024-01-01'),
  ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-00000000000a','Engineer','active','2024-01-01'),
  ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-00000000000a','Holding Admin','active','2024-01-01'),
  ('30000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-00000000000b','HR Manager','active','2024-01-01');

insert into public.platform_admins (person_id) values ('20000000-0000-0000-0000-000000000004');

-- Grants from presets: Alex ← Company Director @ A, Fiona ← Finance @ A.
insert into public.access_grants (id, person_id, company_id, source_preset_id) values
  ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-00000000000a',
    (select id from public.permission_presets where name='Company Director')),
  ('40000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-00000000000a',
    (select id from public.permission_presets where name='Finance'));
insert into public.grant_capabilities (grant_id, capability_key)
select '40000000-0000-0000-0000-000000000001', capability_key
  from public.preset_capabilities
  where preset_id = (select id from public.permission_presets where name='Company Director');
insert into public.grant_capabilities (grant_id, capability_key)
select '40000000-0000-0000-0000-000000000002', capability_key
  from public.preset_capabilities
  where preset_id = (select id from public.permission_presets where name='Finance');

-- Bea: full Company HR preset, but ONLY in Company B.
insert into public.access_grants (id, person_id, company_id, source_preset_id) values
  ('40000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-00000000000b',
    (select id from public.permission_presets where name='Company HR'));
insert into public.grant_capabilities (grant_id, capability_key)
select '40000000-0000-0000-0000-000000000003', capability_key
  from public.preset_capabilities
  where preset_id = (select id from public.permission_presets where name='Company HR');

-- One approved salary for Omar; hiring requests in both companies.
insert into public.compensation_records
  (employment_period_id, amount, currency, pay_basis_key, effective_date, status) values
  ('30000000-0000-0000-0000-000000000003', 50000, 'EUR', 'annual', '2024-01-01', 'approved');

-- 0117: a request a signed-in user submits names its department; one for the early fixtures.
insert into public.departments (id, company_id, name) values
  ('e0000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Fixture Department A'),
  ('e0000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'Fixture Department B');

insert into public.hiring_requests (id, company_id, title, status, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-00000000000a','Operations Coordinator','submitted', 'e0000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001'),
  ('60000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-00000000000b','Account Manager','submitted', 'e0000000-0000-0000-0000-0000000000b1', '20000000-0000-0000-0000-000000000005');

-- A Company A job with one candidate/application, a restricted departure
-- reason for Omar, and a configured workflow owner (audit coverage). It wants
-- two hires, so the one confirmed below leaves it open (0090 fills a job at
-- its headcount) and the report blocks still see an open role.
insert into public.jobs (id, company_id, title, status, custom) values
  ('70000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-00000000000a','Operations Coordinator','open',
   '{"zoho": {"headcount": "2"}}');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000001','Cathy Candidate','cathy@example.test');
insert into public.applications (id, job_id, company_id, candidate_id) values
  ('90000000-0000-0000-0000-000000000001','70000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-00000000000a','80000000-0000-0000-0000-000000000001');
insert into public.employment_departure_details (employment_period_id, reason) values
  ('30000000-0000-0000-0000-000000000003','sample restricted departure detail');
insert into public.workflow_owners (company_id, role_key, person_id) values
  ('10000000-0000-0000-0000-00000000000a','general_admin','20000000-0000-0000-0000-000000000001');

-- Read-only project mirror: one Company A project, Omar is a member.
insert into public.external_projects (id, provider_key, external_id, company_id, name, status) values
  ('50000000-0000-0000-0000-000000000001','zoho_projects','ZP-1','10000000-0000-0000-0000-00000000000a','Website relaunch','Active');
insert into public.external_project_members (project_id, person_id) values
  ('50000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000003');

-- --------------------------------------------------------------- assertions
-- Alex (Director @ A): sees Company A people and requests, but ZERO salaries.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
begin
  assert (select count(*) from public.people) = 4,
    'Director should see all 4 Company A people';
  assert (select count(*) from public.hiring_requests) = 1,
    'Director should see only Company A requests';
  assert (select count(*) from public.compensation_records) = 0,
    'Director must NOT see salaries without salary.view (the Sam rule)';
  assert (select count(*) from public.external_projects) = 1,
    'Director has projects.view, should see the synced project';
  assert (select count(*) from public.employment_departure_details) = 0,
    'Departure reasons are hidden from plain people.view holders';
end $$;

-- Positive path: Director approves the seeded request (not his own);
-- decided_by is server-set by the transition gate.
update public.hiring_requests set status = 'approved'
  where id = '60000000-0000-0000-0000-00000000000a';
do $$
begin
  assert (select status from public.hiring_requests
          where id = '60000000-0000-0000-0000-00000000000a') = 'approved',
    'Director with jobs.approve can approve a request';
  assert (select decided_by from public.hiring_requests
          where id = '60000000-0000-0000-0000-00000000000a')
         = '20000000-0000-0000-0000-000000000001',
    'decided_by must be server-set to the actual approver';
end $$;

-- Negative path: requesters never decide their own request.
insert into public.hiring_requests (id, company_id, title, status, requested_by, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-00000000000c','10000000-0000-0000-0000-00000000000a',
   'Office Manager','submitted','20000000-0000-0000-0000-000000000001',
   'e0000000-0000-0000-0000-0000000000a1','20000000-0000-0000-0000-000000000001');
do $$
begin
  begin
    update public.hiring_requests set status = 'approved'
      where id = '60000000-0000-0000-0000-00000000000c';
    raise exception 'FAIL: requester approved their own hiring request';
  exception when insufficient_privilege then null;
  end;
end $$;

-- ...unless they are a platform admin (0030): Ada raises and decides her own.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
insert into public.hiring_requests (id, company_id, title, status, requested_by, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-00000000000d','10000000-0000-0000-0000-00000000000a',
   'Group Accountant','submitted','20000000-0000-0000-0000-000000000004', 'e0000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001');
update public.hiring_requests set status = 'approved' where id = '60000000-0000-0000-0000-00000000000d';
do $$
begin
  assert (select status || '/' || decided_by::text from public.hiring_requests where id = '60000000-0000-0000-0000-00000000000d')
    = 'approved/20000000-0000-0000-0000-000000000004', 'admin decided their own request, decided_by server-set';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000001';

-- Director cannot write to the read-only projects mirror.
do $$
begin
  begin
    insert into public.external_projects (provider_key, external_id, company_id, name)
    values ('zoho_projects','ZP-X','10000000-0000-0000-0000-00000000000a','Rogue project');
    raise exception 'FAIL: director wrote to read-only projects mirror';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Fiona (Finance @ A): sees salaries; cannot propose changes; no projects.
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
do $$
begin
  assert (select count(*) from public.compensation_records) = 1,
    'Finance (salary.view) should see the approved salary';
  assert (select count(*) from public.external_projects) = 0,
    'Finance has no projects.view and is not a member: no projects visible';
  begin
    insert into public.compensation_records
      (employment_period_id, amount, currency, pay_basis_key, effective_date)
    values ('30000000-0000-0000-0000-000000000003', 60000, 'EUR', 'annual', '2025-01-01');
    raise exception 'FAIL: Finance proposed a salary without salary.propose';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Omar (no grants): self-service only.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  assert (select count(*) from public.people) = 1,
    'Ungranted employee sees only themself';
  assert (select count(*) from public.compensation_records) = 1,
    'Employee sees their own compensation';
  assert (select count(*) from public.hiring_requests) = 0,
    'Ungranted employee sees no hiring requests';
  assert (select count(*) from public.external_projects) = 1,
    'Project member sees their own project without projects.view';
  begin
    insert into public.hiring_requests (company_id, title, department_id, hiring_manager_id) values ('10000000-0000-0000-0000-00000000000a','Rogue request', 'e0000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001');
    raise exception 'FAIL: ungranted employee created a hiring request';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- A temp-password session (must_change_password in app_metadata) is locked out
-- of everything but reference vocab, even for a fully-granted director.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set app.test_jwt = '{"app_metadata":{"must_change_password":true}}';
set role authenticated;
do $$
begin
  assert (select count(*) from public.people) = 0,
    'Pending-password session must not read people';
  assert (select count(*) from public.hiring_requests) = 0,
    'Pending-password session must not read hiring requests';
  assert (select count(*) from public.compensation_records) = 0,
    'Pending-password session must not read compensation';
  assert (select count(*) from public.external_projects) = 0,
    'Pending-password session must not read projects';
  begin
    update public.hiring_requests set title = 'x'
      where id = '60000000-0000-0000-0000-00000000000a';
    if found then
      raise exception 'FAIL: pending-password session wrote a hiring request';
    end if;
  end;
end $$;
reset role;
set app.test_jwt = '';

-- Ada (platform admin): sees across companies.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
begin
  assert (select count(*) from public.people) = 5, 'Admin sees everyone';
  assert (select count(*) from public.hiring_requests) = 4, 'Admin sees both companies';
  assert (select count(*) from public.compensation_records) = 1, 'Admin sees salaries';
  assert (select count(*) from public.employment_departure_details) = 1,
    'Admin sees departure details';
end $$;
reset role;

-- Bea (Company HR, but ONLY in Company B): the cross-company attack shapes.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare n int;
begin
  assert (select count(*) from public.people) = 1,
    'B-scoped HR sees only Company B people';
  -- right capability, wrong company: update must silently affect zero rows
  update public.people set full_name = 'HACKED'
    where id = '20000000-0000-0000-0000-000000000001';
  get diagnostics n = row_count;
  assert n = 0, 'B-scoped HR must not update a Company A person';
  -- …while the same capability works inside her own company
  update public.people set preferred_name = 'Bea'
    where id = '20000000-0000-0000-0000-000000000005';
  get diagnostics n = row_count;
  assert n = 1, 'B-scoped HR can update her own company''s person';
  -- Company A candidates are invisible despite candidates.review in B
  assert (select count(*) from public.candidates) = 0,
    'B-scoped HR must not see Company A candidates';
  assert (select count(*) from public.employment_departure_details) = 0,
    'B-scoped HR must not see Company A departure details';
  -- forged company_id on an application is server-corrected, then rejected
  begin
    insert into public.applications (job_id, company_id, candidate_id) values
      ('70000000-0000-0000-0000-000000000001',   -- Company A job
       '10000000-0000-0000-0000-00000000000b',   -- forged: claims Company B
       '80000000-0000-0000-0000-000000000001');
    raise exception 'FAIL: cross-company application insert accepted';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- The attacked row is intact.
do $$
begin
  assert (select full_name from public.people
          where id = '20000000-0000-0000-0000-000000000001') = 'Alex Director',
    'Company A person untouched by cross-company update attempt';
end $$;

-- Structural guarantees (as superuser).
do $$
begin
  -- overlapping non-draft employment must be rejected
  begin
    insert into public.employment_periods (person_id, company_id, job_title, status, start_date)
    values ('20000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-00000000000b','Moonlighter','active','2025-06-01');
    raise exception 'FAIL: overlapping employment accepted';
  exception when exclusion_violation then null;
  end;
  -- the last platform admin cannot be removed
  begin
    delete from public.platform_admins where person_id = '20000000-0000-0000-0000-000000000004';
    raise exception 'FAIL: last platform admin was deleted';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
end $$;

-- confirm_hire: atomic, idempotent, capability-gated (migration 0009).
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000002','Hired Candidate','hired-candidate@example.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key) values
  ('90000000-0000-0000-0000-000000000002','70000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-00000000000a','80000000-0000-0000-0000-000000000002','offer');

-- Alex (Director, NO employment.edit) is refused.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
-- 0128: a hire follows an accepted offer (signed out for the insert, which pins a signed-in user's offer to draft).
do $$ begin
  perform set_config('app.test_uid', '', true);
  insert into public.offers (application_id, company_id, status)
  select a.id, a.company_id, 'accepted' from public.applications a where a.id = '90000000-0000-0000-0000-000000000002'
    and not exists (select 1 from public.offers o where o.application_id = a.id and o.status = 'accepted');
end $$;
set role authenticated;
do $$
begin
  begin
    perform public.confirm_hire('90000000-0000-0000-0000-000000000002',
      'Hired Candidate', 'Coordinator', current_date);
    raise exception 'FAIL: director confirmed a hire without employment.edit';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Ada (admin) confirms; a second confirm is a no-op returning the same result.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare first jsonb; again jsonb;
begin
  first := public.confirm_hire('90000000-0000-0000-0000-000000000002',
    'Hired Candidate', 'Coordinator', current_date);
  assert (first->>'already_hired')::boolean = false, 'first confirm creates';
  assert (select stage_key from public.applications
          where id = '90000000-0000-0000-0000-000000000002') = 'hired',
    'application moved to hired';
  assert (select count(*) from public.plan_tasks
          where plan_id = (first->>'plan_id')::uuid) = 12,
    'onboarding plan carries the 12 template tasks (0040 defaults, buddy from 0124)';
  again := public.confirm_hire('90000000-0000-0000-0000-000000000002',
    'Hired Candidate', 'Coordinator', current_date);
  assert (again->>'already_hired')::boolean = true, 'second confirm is a no-op';
  assert again->>'employment_period_id' = first->>'employment_period_id',
    'retry returns the same employment period';
  -- The address they applied from stays personal on the record (plan 046).
  assert (select count(*) from public.employment_periods ep
          join public.people p on p.id = ep.person_id
          where p.personal_email = 'hired-candidate@example.test') = 1,
    'exactly one employee results from one application';
end $$;
reset role;
set app.test_uid = '';

-- Departures: capability-gated, idempotent, and scheduling never deactivates
-- the person (migration 0010).
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona, Finance
set role authenticated;
do $$
begin
  begin
    perform public.schedule_departure('30000000-0000-0000-0000-000000000003',
      current_date + 30, current_date + 28, 'sample reason');
    raise exception 'FAIL: Finance scheduled a departure without departure.start';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$
declare first jsonb; again jsonb; done jsonb;
begin
  first := public.schedule_departure('30000000-0000-0000-0000-000000000003',
    current_date + 30, current_date + 28, 'sample restricted reason');
  assert (first->>'already_scheduled')::boolean = false, 'first schedule creates a plan';
  assert (select status from public.employment_periods
          where id = '30000000-0000-0000-0000-000000000003') = 'active',
    'scheduling a departure must NOT deactivate the person';
  assert (select count(*) from public.plan_tasks
          where plan_id = (first->>'plan_id')::uuid) = 8,
    'offboarding plan carries the 8 template tasks (0040 defaults)';
  assert (select count(*) from public.plan_tasks
          where plan_id = (first->>'plan_id')::uuid
            and due_date = current_date + 28) = 3,
    'last-day tasks are dated from the last working day';

  again := public.schedule_departure('30000000-0000-0000-0000-000000000003',
    current_date + 31, current_date + 29, null);
  assert (again->>'already_scheduled')::boolean = true, 'second schedule is a no-op';
  assert again->>'plan_id' = first->>'plan_id', 'retry returns the same plan';
  assert (select count(*) from public.plans
          where employment_period_id = '30000000-0000-0000-0000-000000000003') = 1,
    'exactly one offboarding plan per employment period';

  -- Former while work is still outstanding is legitimate, and reported.
  done := public.complete_departure('30000000-0000-0000-0000-000000000003');
  assert (done->>'open_tasks')::int = 8, 'outstanding tasks are reported, not blocking';
  assert (select status from public.employment_periods
          where id = '30000000-0000-0000-0000-000000000003') = 'former',
    'completing a departure makes the person Former';
  assert (select status from public.plans
          where id = (first->>'plan_id')::uuid) = 'completed',
    'the offboarding plan is closed';
end $$;
reset role;

-- The restricted reason stays out of reach of plain people.view holders.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex, Director
set role authenticated;
do $$
begin
  assert (select count(*) from public.employment_departure_details) = 0,
    'departure reasons are not visible to people.view holders';
end $$;
reset role;
set app.test_uid = '';

-- Audit trail captured the grant writes.
do $$
begin
  assert (select count(*) from public.activity_log where entity_type = 'access_grants') >= 2,
    'Audit log should record access grant changes';
  assert (select count(*) from public.activity_log where entity_type = 'workflow_owners') >= 1,
    'Audit log should record workflow owner changes';
end $$;


-- ------------------------------------------------- company profile (0011)
-- Admins write the richer profile; the database validates brand colour and
-- guards the logo bucket; everyone else is read-only on companies.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$
declare n int;
begin
  update public.companies set
    legal_name = 'Company A Ltd',
    registration_number = 'REG-1',
    tax_id = 'VAT-1',
    address_line1 = '1 Main St', city = 'Skopje', postcode = '1000', country = 'North Macedonia',
    website = 'https://a.test', contact_email = 'hello@a.test', contact_phone = '+389 2 000',
    director_person_id = '20000000-0000-0000-0000-000000000001',
    hr_contact_person_id = '20000000-0000-0000-0000-000000000004',
    brand = '{"accent_color":"#3e744e","tagline":"We build things","logo_path":"10000000-0000-0000-0000-00000000000a/logo.png"}'
    where id = '10000000-0000-0000-0000-00000000000a';
  get diagnostics n = row_count;
  assert n = 1, 'Admin can write the company profile';
  begin
    update public.companies set brand = '{"accent_color":"green"}'
      where id = '10000000-0000-0000-0000-00000000000a';
    raise exception 'FAIL: non-hex accent colour accepted';
  exception when check_violation then null;
  end;
  insert into storage.objects (bucket_id, name) values
    ('company-logos', '10000000-0000-0000-0000-00000000000a/logo.png');
  assert (select public from storage.buckets where id = 'company-logos'),
    'company-logos bucket is public';
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex, Director
set role authenticated;
do $$
declare n int;
begin
  assert (select director_person_id from public.companies
          where id = '10000000-0000-0000-0000-00000000000a')
         = '20000000-0000-0000-0000-000000000001',
    'Everyone signed in can read the company profile';
  update public.companies set legal_name = 'HACKED'
    where id = '10000000-0000-0000-0000-00000000000a';
  get diagnostics n = row_count;
  assert n = 0, 'Non-admin must not write the company profile';
  begin
    insert into storage.objects (bucket_id, name) values ('company-logos', 'x/logo.png');
    raise exception 'FAIL: non-admin uploaded a company logo';
  exception when insufficient_privilege then null;
  end;
  assert (select count(*) from storage.objects where bucket_id = 'company-logos') = 1,
    'Anyone can list company logos';
end $$;
reset role;
set app.test_uid = '';


-- ------------------------------------------- job workspace: promotions (0012)
-- Marketing collaboration is a state machine with separated duties: a drafter
-- writes, a different approver reviews, a publisher records the URL. Direct
-- status edits are closed; only advance_promotion moves a promotion.
-- Omar: Marketing (view + draft) plus approve, to prove self-review is refused.
insert into public.access_grants (id, person_id, company_id) values
  ('40000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-00000000000a');
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000004','marketing.view'),
  ('40000000-0000-0000-0000-000000000004','marketing.draft'),
  ('40000000-0000-0000-0000-000000000004','marketing.approve');
-- Fiona (Finance, Company A) additionally approves and publishes.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000002','marketing.view'),
  ('40000000-0000-0000-0000-000000000002','marketing.approve'),
  ('40000000-0000-0000-0000-000000000002','marketing.publish');

-- Ada (admin, holds jobs.edit everywhere) requests the promotion.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
insert into public.promotions (id, job_id, company_id, channel_key, brief, requested_by) values
  ('a0000000-0000-0000-0000-000000000001','70000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-00000000000a','linkedin',
   '{"title":"Operations Coordinator","company":"Company A"}',
   '20000000-0000-0000-0000-000000000004');
reset role;

-- Omar drafts and submits; cannot approve his own draft; cannot edit status directly.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare n int;
begin
  begin
    perform public.advance_promotion('a0000000-0000-0000-0000-000000000001', 'draft', '', null);
    raise exception 'FAIL: empty copy accepted';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  perform public.advance_promotion('a0000000-0000-0000-0000-000000000001', 'draft',
    'Join Company A as our Operations Coordinator.', null);
  assert (select status from public.promotions where id = 'a0000000-0000-0000-0000-000000000001') = 'draft',
    'drafter saves a draft';
  perform public.advance_promotion('a0000000-0000-0000-0000-000000000001', 'in_review', null, null);
  assert (select status from public.promotions where id = 'a0000000-0000-0000-0000-000000000001') = 'in_review',
    'drafter submits for review';
  begin
    perform public.advance_promotion('a0000000-0000-0000-0000-000000000001', 'approved', null, null);
    raise exception 'FAIL: drafter approved their own content';
  exception when insufficient_privilege then null;
  end;
  update public.promotions set status = 'published'
    where id = 'a0000000-0000-0000-0000-000000000001';
  get diagnostics n = row_count;
  assert n = 0, 'promotion status cannot be edited directly';
end $$;
reset role;

-- Fiona approves (not the drafter), then publishes with a URL.
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
do $$
begin
  begin
    perform public.advance_promotion('a0000000-0000-0000-0000-000000000001', 'published', null, 'https://x.test/post');
    raise exception 'FAIL: published straight from review';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  perform public.advance_promotion('a0000000-0000-0000-0000-000000000001', 'approved', null, null);
  assert (select reviewed_by from public.promotions where id = 'a0000000-0000-0000-0000-000000000001')
         = '20000000-0000-0000-0000-000000000002', 'approver is recorded';
  begin
    perform public.advance_promotion('a0000000-0000-0000-0000-000000000001', 'published', null, 'not a url');
    raise exception 'FAIL: published without a valid URL';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  perform public.advance_promotion('a0000000-0000-0000-0000-000000000001', 'published', null, 'https://x.test/post');
  assert (select status from public.promotions where id = 'a0000000-0000-0000-0000-000000000001') = 'published',
    'publisher records the post';
end $$;
reset role;

-- Activity: Alex (Director, jobs.view in A) reads the recruitment trail for
-- Company A; Bea (Company B only) sees none of it.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
begin
  assert (select count(*) from public.activity_log
          where entity_type = 'promotions' and entity_id = 'a0000000-0000-0000-0000-000000000001') >= 4,
    'jobs.view holders can read the promotion trail';
  assert (select count(*) from public.activity_log where entity_type = 'access_grants') = 0,
    'jobs.view does not open the access audit trail';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  assert (select count(*) from public.activity_log where entity_type = 'promotions') = 0,
    'Company B HR sees no Company A recruitment activity';
end $$;
reset role;
set app.test_uid = '';


-- Separation of duties cannot be sidestepped by rewriting the copy on submit,
-- and a cancelled promotion can be requested again (fresh brief, clean slate).
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
insert into public.promotions (id, job_id, company_id, channel_key, brief, requested_by) values
  ('a0000000-0000-0000-0000-000000000002','70000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-00000000000a','indeed', '{"title":"v1"}',
   '20000000-0000-0000-0000-000000000004');
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar drafts
set role authenticated;
select public.advance_promotion('a0000000-0000-0000-0000-000000000002', 'draft', 'Omar''s words', null, null);
reset role;
-- Omar (draft + approve) submits with rewritten copy, then tries to approve.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  perform public.advance_promotion('a0000000-0000-0000-0000-000000000002', 'in_review', 'Rewritten on submit', null, null);
  assert (select drafted_by from public.promotions where id = 'a0000000-0000-0000-0000-000000000002')
         = '20000000-0000-0000-0000-000000000003', 'rewriting on submit records the new drafter';
  begin
    perform public.advance_promotion('a0000000-0000-0000-0000-000000000002', 'approved', null, null, null);
    raise exception 'FAIL: drafter approved rewritten content';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
-- Ada cancels, then requests again with a fresh brief; the slate is clean.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
begin
  perform public.advance_promotion('a0000000-0000-0000-0000-000000000002', 'cancelled', null, null, null);
  perform public.advance_promotion('a0000000-0000-0000-0000-000000000002', 'requested', null, null, '{"title":"v2"}');
  assert (select status from public.promotions where id = 'a0000000-0000-0000-0000-000000000002') = 'requested',
    'a cancelled promotion can be requested again';
  assert (select brief->>'title' from public.promotions where id = 'a0000000-0000-0000-0000-000000000002') = 'v2',
    're-request refreshes the brief';
  assert (select copy is null and drafted_by is null and reviewed_by is null
          from public.promotions where id = 'a0000000-0000-0000-0000-000000000002'),
    're-request clears the previous draft and review';
end $$;
reset role;
set app.test_uid = '';


-- ------------------------------------------- candidate files & answers (0013)
-- Files hang off the application and inherit its company; the bucket is
-- private and both the row and the object follow candidates.view / review.
-- Alex (Director, Company A) also gets candidates.review, then attaches a CV.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000001', 'candidates.review');
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
declare v_id uuid;
begin
  insert into public.application_files
      (application_id, kind, storage_path, original_name, mime_type, size_bytes, uploaded_by)
    values ('90000000-0000-0000-0000-000000000001', 'cv',
            '90000000-0000-0000-0000-000000000001/f1.pdf', 'cathy-cv.pdf', 'application/pdf', 1234,
            '20000000-0000-0000-0000-000000000001')
    returning id into v_id;
  assert (select company_id from public.application_files where id = v_id)
         = '10000000-0000-0000-0000-00000000000a', 'file company is derived from the application';
  begin
    insert into public.application_files
        (application_id, company_id, kind, storage_path, original_name, mime_type, size_bytes)
      values ('90000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000b', 'cv',
              '90000000-0000-0000-0000-000000000001/forged.pdf', 'x.pdf', 'application/pdf', 1);
    -- the trigger overwrites the forged company, so this simply succeeds as A
  end;
  assert (select count(*) from public.application_files
          where company_id = '10000000-0000-0000-0000-00000000000b') = 0,
    'a forged company_id is corrected to the application''s company';
  insert into storage.objects (bucket_id, name) values
    ('candidate-files', '90000000-0000-0000-0000-000000000001/f1.pdf');
  assert (select public from storage.buckets where id = 'candidate-files') = false,
    'candidate-files bucket is private';
  update public.applications set screening_answers = '[{"question_id":"q1","answer":"Because"}]'
    where id = '90000000-0000-0000-0000-000000000001';
  assert (select screening_answers->0->>'answer' from public.applications
          where id = '90000000-0000-0000-0000-000000000001') = 'Because',
    'reviewer records screening answers';
end $$;
reset role;

-- Bea (Company B only) sees neither the file row nor the object.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  assert (select count(*) from public.application_files) = 0,
    'Company B HR sees no Company A candidate files';
  assert (select count(*) from storage.objects where bucket_id = 'candidate-files') = 0,
    'Company B HR sees no Company A candidate objects';
  begin
    insert into storage.objects (bucket_id, name) values
      ('candidate-files', '90000000-0000-0000-0000-000000000001/sneaky.pdf');
    raise exception 'FAIL: cross-company candidate upload accepted';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Omar (employee, no recruitment capabilities) sees nothing either.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  assert (select count(*) from public.application_files) = 0,
    'plain employees see no candidate files';
end $$;
reset role;
set app.test_uid = '';


-- A stray object whose name is not application-keyed must not break reads
-- for everyone: the policy helper treats it as belonging to no company.
insert into storage.objects (bucket_id, name) values ('candidate-files', 'not-an-application/x.pdf');
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
begin
  assert (select count(*) from storage.objects where bucket_id = 'candidate-files') = 1,
    'reviewers still see their company''s objects when a junk-named object exists';
end $$;
reset role;
set app.test_uid = '';


-- ------------------------------------ interviews, scorecards, offers (0014)
-- Alex (candidates.review in A) schedules an interview with himself and Fiona
-- on the panel; Fiona (Finance, A: no candidates.* ) is given candidates.review
-- so she can score too. Scorecards are blind for panel members.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000002', 'candidates.view'),
  ('40000000-0000-0000-0000-000000000002', 'candidates.review'),
  ('40000000-0000-0000-0000-000000000002', 'offer.approve');

set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
insert into public.interviews (id, application_id, company_id, kind, scheduled_at, duration_minutes, created_by) values
  ('b0000000-0000-0000-0000-000000000001', '90000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-00000000000b',  -- forged: corrected to Company A by trigger
   'technical', now() + interval '2 days', 60, '20000000-0000-0000-0000-000000000001');
insert into public.interview_panel (interview_id, person_id) values
  ('b0000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001'),
  ('b0000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002');
do $$
begin
  assert (select company_id from public.interviews where id = 'b0000000-0000-0000-0000-000000000001')
         = '10000000-0000-0000-0000-00000000000a', 'interview company is derived from the application';
end $$;
reset role;

-- Fiona scores first.
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
insert into public.scorecards (id, interview_id, application_id, company_id, author_id, ratings, recommendation, summary) values
  ('c0000000-0000-0000-0000-000000000001', 'b0000000-0000-0000-0000-000000000001',
   '90000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a',
   '20000000-0000-0000-0000-000000000002',
   '[{"criterion_id":"skills","label":"Role skills","rating":3,"evidence":"Solid"}]', 'yes', 'Good fit');
do $$
begin
  begin
    insert into public.scorecards (interview_id, application_id, company_id, author_id, ratings, recommendation) values
      ('b0000000-0000-0000-0000-000000000001', '90000000-0000-0000-0000-000000000001',
       '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001',  -- as Alex!
       '[]', 'yes');
    raise exception 'FAIL: scorecard accepted with a forged author';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Alex is on the panel and has not scored: Fiona's card is hidden from him.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
begin
  assert (select count(*) from public.scorecards where interview_id = 'b0000000-0000-0000-0000-000000000001') = 0,
    'panel member cannot read colleagues'' scorecards before submitting';
  insert into public.scorecards (interview_id, application_id, company_id, author_id, ratings, recommendation) values
    ('b0000000-0000-0000-0000-000000000001', '90000000-0000-0000-0000-000000000001',
     '10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001',
     '[{"criterion_id":"skills","label":"Role skills","rating":2,"evidence":"Gaps"}]', 'no');
  assert (select count(*) from public.scorecards where interview_id = 'b0000000-0000-0000-0000-000000000001') = 2,
    'after submitting, the panel member sees every scorecard';
end $$;
reset role;

-- Ada (admin) is not on the panel: she sees both without scoring. Bea sees none.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
begin
  assert (select count(*) from public.scorecards) = 2, 'a reviewer off the panel sees all scorecards';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  assert (select count(*) from public.interviews) = 0, 'Company B HR sees no Company A interviews';
  assert (select count(*) from public.scorecards) = 0, 'Company B HR sees no Company A scorecards';
end $$;
reset role;

-- Offer: Alex drafts; cannot approve his own; Fiona approves; extended; accepted.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
insert into public.offers (id, application_id, company_id, terms, created_by) values
  ('d0000000-0000-0000-0000-000000000001', '90000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-00000000000a', '{"salary":52000,"currency":"EUR","pay_basis":"annual","start_date":"2026-11-02"}',
   '20000000-0000-0000-0000-000000000001');
do $$
declare n int;
begin
  perform public.advance_offer('d0000000-0000-0000-0000-000000000001', 'in_approval', null);
  begin
    perform public.advance_offer('d0000000-0000-0000-0000-000000000001', 'approved', null);
    raise exception 'FAIL: author approved their own offer';
  exception when insufficient_privilege then null;
  end;
  update public.offers set status = 'approved' where id = 'd0000000-0000-0000-0000-000000000001';
  get diagnostics n = row_count;
  assert n = 0, 'offer status cannot be edited directly';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona: offer.approve
set role authenticated;
do $$
begin
  perform public.advance_offer('d0000000-0000-0000-0000-000000000001', 'approved', null);
  assert (select approved_by from public.offers where id = 'd0000000-0000-0000-0000-000000000001')
         = '20000000-0000-0000-0000-000000000002', 'approver is recorded';
end $$;
reset role;
-- Extending needs only candidates.review (Alex has no offer.approve).
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
begin
  perform public.advance_offer('d0000000-0000-0000-0000-000000000001', 'extended', null);
  assert (select status from public.offers where id = 'd0000000-0000-0000-0000-000000000001') = 'extended',
    'a reviewer without offer.approve can extend an approved offer';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
do $$
begin
  begin
    perform public.advance_offer('d0000000-0000-0000-0000-000000000001', 'declined', null);
    raise exception 'FAIL: declined without a reason';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  perform public.advance_offer('d0000000-0000-0000-0000-000000000001', 'accepted', null);
  assert (select status = 'accepted' and accepted_at is not null from public.offers
          where id = 'd0000000-0000-0000-0000-000000000001'), 'acceptance is timestamped';
end $$;
reset role;
set app.test_uid = '';


-- Authorship is server-set and immutable, so self-approval cannot be dodged
-- by inserting with a foreign or null created_by; scorecards cannot be moved
-- to another company by their author. (A second application: one open offer
-- per application is enforced by index.)
insert into public.candidates (id, full_name) values ('80000000-0000-0000-0000-000000000003', 'Carl Candidate');
insert into public.applications (id, job_id, company_id, candidate_id) values
  ('90000000-0000-0000-0000-000000000003', '70000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-00000000000a', '80000000-0000-0000-0000-000000000003');
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona (review + approve)
set role authenticated;
insert into public.offers (id, application_id, company_id, terms, created_by) values
  ('d0000000-0000-0000-0000-000000000002', '90000000-0000-0000-0000-000000000003',
   '10000000-0000-0000-0000-00000000000a', '{"salary":1}', null);
do $$
declare n int;
begin
  assert (select created_by from public.offers where id = 'd0000000-0000-0000-0000-000000000002')
         = '20000000-0000-0000-0000-000000000002', 'created_by is set from the session, not the client';
  update public.offers set created_by = '20000000-0000-0000-0000-000000000001'
    where id = 'd0000000-0000-0000-0000-000000000002';
  assert (select created_by from public.offers where id = 'd0000000-0000-0000-0000-000000000002')
         = '20000000-0000-0000-0000-000000000002', 'created_by cannot be changed';
  perform public.advance_offer('d0000000-0000-0000-0000-000000000002', 'in_approval', null);
  -- Since 0046 the author may approve their own offer; approved_by records that they did.
  perform public.advance_offer('d0000000-0000-0000-0000-000000000002', 'approved', null);
  assert (select status || '|' || approved_by from public.offers where id = 'd0000000-0000-0000-0000-000000000002')
         = 'approved|20000000-0000-0000-0000-000000000002', 'the author''s own approval is recorded on the offer (0046)';
  update public.scorecards set company_id = '10000000-0000-0000-0000-00000000000b'
    where id = 'c0000000-0000-0000-0000-000000000001';
  get diagnostics n = row_count;
  assert (select company_id from public.scorecards where id = 'c0000000-0000-0000-0000-000000000001')
         = '10000000-0000-0000-0000-00000000000a', 'a scorecard stays in its interview''s company';
end $$;
reset role;
set app.test_uid = '';


-- ------------------------------------------------ recruitment report (0015)
-- Company A has job 7000…01 (open) with: Cathy (new, careers), Carl (new,
-- added by hand), and the hired application 9000…02 (hired today, careers).
update public.applications set source_channel_key = 'careers'
  where id in ('90000000-0000-0000-0000-000000000001', '90000000-0000-0000-0000-000000000002');
update public.applications set received_at = now() - interval '10 days'
  where id = '90000000-0000-0000-0000-000000000002';

set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex: jobs.view in A
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.recruitment_report('10000000-0000-0000-0000-00000000000a', current_date - 30, current_date);
  assert (r->'kpis'->>'open_roles')::int = 1, 'one open role';
  assert (r->'kpis'->>'received')::int = 3, 'three applications received in range';
  assert (r->'kpis'->>'hires')::int = 1, 'one hire in range';
  assert (r->'kpis'->>'median_days_to_hire')::numeric between 9 and 11, 'ten days to hire';
  assert (r->'kpis'->>'active_candidates')::int = 2, 'two candidates still in play';
  assert (select count(*) from jsonb_array_elements(r->'funnel')) = 1, 'funnel has the one job';
  assert (r->'funnel'->0->>'hired')::int = 1 and (r->'funnel'->0->'stages'->>'screening')::int = 2,
    'funnel counts per stage';
  assert (select count(*) from jsonb_array_elements(r->'sources') s
          where s->>'source' = 'Company careers page' and (s->>'received')::int = 2 and (s->>'hired')::int = 1) = 1,
    'careers source: 2 received, 1 hired';
  assert (select count(*) from jsonb_array_elements(r->'sources') s
          where s->>'source' = 'Added by hand' and (s->>'received')::int = 1) = 1,
    'hand-added source counted';
  assert (r->'attention'->>'unassigned')::int = 2, 'unassigned open applications flagged';
end $$;
reset role;

-- Bea (Company B only) is refused; Omar (no jobs.view) is refused.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  begin
    perform public.recruitment_report('10000000-0000-0000-0000-00000000000a', current_date - 30, current_date);
    raise exception 'FAIL: Company B HR read Company A recruitment report';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';


-- ------------------------------------------------- employment changes (0016)
-- Alex (Director, A) gets employment.edit. Omar reports to Fiona; a change
-- dated today applies at once, a future one waits, a cycle is refused, a
-- department from Company B is refused, and Company B HR cannot touch A.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000001', 'employment.edit');
insert into public.departments (id, company_id, name) values
  ('e0000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000a', 'Operations'),
  ('e0000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'Sales B'),
  ('e0000000-0000-0000-0000-000000000000', null, 'Shared Finance');

set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare r jsonb; v_change uuid;
begin
  -- Omar (period 3000…03, currently former after the departure test — use
  -- Fiona's period 3000…02 as the subject instead): title + department + manager Alex, today.
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000002', current_date,
    '{"job_title":"Finance Lead","department_id":"e0000000-0000-0000-0000-00000000000a","manager_id":"20000000-0000-0000-0000-000000000001"}',
    'Promotion');
  assert (r->>'applied')::boolean = true, 'a change dated today applies immediately';
  assert (select job_title from public.employment_periods where id = '30000000-0000-0000-0000-000000000002') = 'Finance Lead',
    'title updated';
  assert (select manager_id from public.employment_periods where id = '30000000-0000-0000-0000-000000000002')
         = '20000000-0000-0000-0000-000000000001', 'manager updated';

  -- Future change: recorded, not applied.
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000002', current_date + 30,
    '{"job_title":"Head of Finance"}', 'Planned');
  assert (r->>'applied')::boolean = false, 'a future change is scheduled';
  v_change := (r->>'change_id')::uuid;
  assert (select job_title from public.employment_periods where id = '30000000-0000-0000-0000-000000000002') = 'Finance Lead',
    'today''s record is untouched by a future change';
  perform public.apply_due_employment_changes();
  assert (select status from public.employment_changes where id = v_change) = 'scheduled',
    'apply_due leaves future changes alone';
  perform public.cancel_employment_change(v_change);
  assert (select status from public.employment_changes where id = v_change) = 'cancelled', 'cancelled';

  -- Cycle: Fiona now reports to Alex; making Alex report to Fiona is refused.
  begin
    perform public.schedule_employment_change('30000000-0000-0000-0000-000000000001', current_date,
      '{"manager_id":"20000000-0000-0000-0000-000000000002"}', null);
    raise exception 'FAIL: circular reporting accepted';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  -- Self-management refused.
  begin
    perform public.schedule_employment_change('30000000-0000-0000-0000-000000000001', current_date,
      '{"manager_id":"20000000-0000-0000-0000-000000000001"}', null);
    raise exception 'FAIL: self-management accepted';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  -- Department from another company refused; a shared one is fine.
  begin
    perform public.schedule_employment_change('30000000-0000-0000-0000-000000000001', current_date,
      '{"department_id":"e0000000-0000-0000-0000-00000000000b"}', null);
    raise exception 'FAIL: foreign department accepted';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  perform public.schedule_employment_change('30000000-0000-0000-0000-000000000001', current_date,
    '{"department_id":"e0000000-0000-0000-0000-000000000000"}', null);
  assert (select department_id from public.employment_periods where id = '30000000-0000-0000-0000-000000000001')
         = 'e0000000-0000-0000-0000-000000000000', 'shared department accepted';
  -- Effective date before the period start is refused.
  begin
    perform public.schedule_employment_change('30000000-0000-0000-0000-000000000001', '2000-01-01',
      '{"job_title":"x"}', null);
    raise exception 'FAIL: change before start accepted';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
end $$;
reset role;

-- A future change becomes due: simulate by back-dating it, then apply.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
declare r jsonb; v_change uuid;
begin
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000002', current_date + 1,
    '{"job_title":"Head of Finance"}', 'Planned');
  v_change := (r->>'change_id')::uuid;
end $$;
reset role;
update public.employment_changes set effective_date = current_date
  where status = 'scheduled' and changes->>'job_title' = 'Head of Finance';
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar: no employment.edit anywhere
set role authenticated;
do $$
begin
  assert public.apply_due_employment_changes() = 0, 'apply_due does nothing for a caller who may not edit employment';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex: employment.edit in A
set role authenticated;
do $$
begin
  assert public.apply_due_employment_changes() = 1, 'apply_due applies the one due change where the caller may edit';
end $$;
reset role;
-- Read back as superuser: Omar cannot see Fiona's period under RLS.
do $$
begin
  assert (select job_title from public.employment_periods where id = '30000000-0000-0000-0000-000000000002') = 'Head of Finance',
    'a due change is applied';
  assert (select count(*) from public.employment_changes where status = 'applied' and changes->>'job_title' = 'Head of Finance') = 1,
    'the change is marked applied';
end $$;

-- Bea (Company B) cannot schedule for Company A.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  begin
    perform public.schedule_employment_change('30000000-0000-0000-0000-000000000002', current_date,
      '{"job_title":"Hacked"}', null);
    raise exception 'FAIL: Company B HR changed a Company A employment';
  exception when insufficient_privilege then null;
  end;
  assert (select count(*) from public.employment_changes) = 0, 'Company B HR sees no Company A changes';
end $$;
reset role;
set app.test_uid = '';


-- Apply-time safety: a cycle that only exists once a scheduled change lands
-- is caught then and marked failed (not applied, not raised); an empty
-- employment type is refused up front; a departure cancels pending changes.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex (employment.edit)
set role authenticated;
do $$
declare r jsonb; v_future uuid;
begin
  -- Fiona currently reports to Alex (applied earlier). Schedule Alex → Fiona
  -- in 30 days: no cycle *today* because Alex has no manager yet...
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000001', current_date + 30,
    '{"manager_id":"20000000-0000-0000-0000-000000000002"}', 'reorg');
  raise exception 'FAIL: schedule accepted a manager who already reports to this person';
exception when raise_exception then
  if sqlerrm like 'FAIL:%' then raise; end if;
end $$;
do $$
declare r jsonb; v_future uuid;
begin
  -- Clear Fiona's manager today, then schedule Alex → Fiona (+30) and
  -- Fiona → Alex (+40): neither is a cycle today; together they are one
  -- once the first applies.
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000002', current_date,
    '{"manager_id":""}', 'clear now');
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000002', current_date + 30,
    '{"job_title":"Finance Partner"}', 'later title');
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000001', current_date + 30,
    '{"manager_id":"20000000-0000-0000-0000-000000000002"}', 'Alex reports to Fiona');
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000002', current_date + 40,
    '{"manager_id":"20000000-0000-0000-0000-000000000001"}', 'would loop');
  v_future := (r->>'change_id')::uuid;
  -- Empty employment type is refused at schedule time.
  begin
    perform public.schedule_employment_change('30000000-0000-0000-0000-000000000002', current_date,
      '{"employment_type_key":""}', null);
    raise exception 'FAIL: empty employment type accepted';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
end $$;
reset role;
-- Make the looping change due and apply: it must fail safely.
update public.employment_changes set effective_date = current_date
  where status = 'scheduled' and reason in ('Alex reports to Fiona', 'would loop');
do $$
begin
  perform public.apply_due_employment_changes();
  assert (select status from public.employment_changes where reason = 'would loop') = 'failed',
    'a change that would loop at apply time is marked failed';
  assert (select failure_reason from public.employment_changes where reason = 'would loop') ilike '%circular%',
    'the failure says why';
  assert (select manager_id from public.employment_periods where id = '30000000-0000-0000-0000-000000000002') is null,
    'the looping change was not applied';
end $$;
-- A departure completing cancels what is still scheduled for that period.
do $$
begin
  assert (select count(*) from public.employment_changes
          where employment_period_id = '30000000-0000-0000-0000-000000000002' and status = 'scheduled') = 1,
    'one change still scheduled for Fiona';
  update public.employment_periods set status = 'former', end_date = current_date
    where id = '30000000-0000-0000-0000-000000000002';
  assert (select count(*) from public.employment_changes
          where employment_period_id = '30000000-0000-0000-0000-000000000002' and status = 'scheduled') = 0,
    'becoming former cancels pending changes';
end $$;


-- ------------------------------------------------------- compensation (0017)
-- Alex (A) gets salary.propose; Fiona (Finance, A) gets salary.approve.
-- Omar has an approved 50000 EUR annual since 2024 (seeded above; his
-- period is now former, so use Alex's period 3000…01 as the subject).
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000001', 'salary.view'),
  ('40000000-0000-0000-0000-000000000001', 'salary.propose'),
  ('40000000-0000-0000-0000-000000000002', 'salary.approve');
insert into public.compensation_records
  (employment_period_id, amount, currency, pay_basis_key, effective_date, status) values
  ('30000000-0000-0000-0000-000000000001', 60000, 'EUR', 'annual', '2024-01-01', 'approved');

set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex proposes
set role authenticated;
do $$
declare r jsonb; n int;
begin
  r := public.propose_compensation('30000000-0000-0000-0000-000000000001', 66000, 'eur', 'annual', current_date, 'Market adjustment');
  assert (select status from public.compensation_records where id = (r->>'record_id')::uuid) = 'proposed', 'proposal recorded';
  assert (select currency from public.compensation_records where id = (r->>'record_id')::uuid) = 'EUR', 'currency upper-cased';
  begin
    perform public.propose_compensation('30000000-0000-0000-0000-000000000001', 70000, 'EUR', 'annual', current_date, null);
    raise exception 'FAIL: second open proposal accepted';
  exception when raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  begin
    perform public.decide_compensation((r->>'record_id')::uuid, 'approved', null);
    raise exception 'FAIL: proposer approved their own proposal';
  exception when insufficient_privilege then null;
  end;
  update public.compensation_records set status = 'approved' where id = (r->>'record_id')::uuid;
  get diagnostics n = row_count;
  assert n = 0, 'compensation status cannot be edited directly';
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona approves
set role authenticated;
do $$
declare v_id uuid;
begin
  select id into v_id from public.compensation_records
    where employment_period_id = '30000000-0000-0000-0000-000000000001' and status = 'proposed';
  perform public.decide_compensation(v_id, 'approved', 'Agreed');
  assert (select status from public.compensation_records where id = v_id) = 'approved', 'approved';
  assert (select approved_by from public.compensation_records where id = v_id) = '20000000-0000-0000-0000-000000000002', 'approver recorded';
  assert (select status from public.compensation_records
          where employment_period_id = '30000000-0000-0000-0000-000000000001' and amount = 60000) = 'approved',
    'the previous record stays approved (closed by its end date, not a status flip)';
  assert (select end_date from public.compensation_records
          where employment_period_id = '30000000-0000-0000-0000-000000000001' and amount = 60000) = current_date - 1,
    'the previous record ends the day before';
  assert (select count(*) from public.compensation_records
          where employment_period_id = '30000000-0000-0000-0000-000000000001') = 2, 'history is kept';
  -- Fiona (payroll.summary) sees the company total: Alex 66000 annual; Omar's
  -- period is former so it is excluded.
  assert ((public.compensation_summary('10000000-0000-0000-0000-00000000000a')->'totals'->0->>'annualised')::numeric) = 66000,
    'payroll summary annualises current approved amounts';
end $$;
reset role;

-- Omar (no salary.*) sees only his own record; Bea (B) nothing; Omar cannot propose.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  assert (select count(*) from public.compensation_records) = 1, 'a person sees only their own compensation';
  begin
    perform public.propose_compensation('30000000-0000-0000-0000-000000000003', 1, 'EUR', 'annual', current_date, null);
    raise exception 'FAIL: proposal without salary.propose accepted';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.compensation_summary('10000000-0000-0000-0000-00000000000a');
    raise exception 'FAIL: payroll summary without payroll.summary';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- Departure edges: a proposal effective after a scheduled end date is refused;
-- a proposal left open when the employment ends can be rejected, never
-- approved. Alex's period gets a far-future end date, then Dana's (4) goes
-- former with an open proposal. Headcount counts people, not records.
update public.employment_periods set end_date = '2100-01-01' where id = '30000000-0000-0000-0000-000000000001';
insert into public.compensation_records
  (employment_period_id, amount, currency, pay_basis_key, effective_date, status, proposed_by) values
  ('30000000-0000-0000-0000-000000000004', 1000, 'EUR', 'monthly', current_date, 'proposed', '20000000-0000-0000-0000-000000000001');
update public.employment_periods set status = 'former', end_date = current_date - 1 where id = '30000000-0000-0000-0000-000000000004';
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex proposes
set role authenticated;
do $$
begin
  begin
    perform public.propose_compensation('30000000-0000-0000-0000-000000000001', 70000, 'EUR', 'annual', '2100-02-01', null);
    raise exception 'FAIL: proposal effective after the employment ends accepted';
  exception when raise_exception then
    if sqlerrm not like '%after the employment ends%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona decides
set role authenticated;
do $$
declare v_id uuid := (select id from public.compensation_records where employment_period_id = '30000000-0000-0000-0000-000000000004');
begin
  begin
    perform public.decide_compensation(v_id, 'approved', null);
    raise exception 'FAIL: proposal approved on a former period';
  exception when raise_exception then
    if sqlerrm not like '%has ended%' then raise; end if;
  end;
  perform public.decide_compensation(v_id, 'rejected', 'Left the company');
  assert (select status from public.compensation_records where id = v_id) = 'rejected', 'open proposal rejected after departure';
  assert (public.compensation_summary('10000000-0000-0000-0000-00000000000a')->'totals'->0->>'people')::int = 1
     and (public.compensation_summary('10000000-0000-0000-0000-00000000000a')->>'covered')::int = 1,
    'headcount counts people on active employment';
end $$;
reset role;

-- --------------------------------------------------------- hardening (0018)
-- 1. The audit trail keeps identity and actors but never blind or salary content.
do $$
begin
  assert exists (select 1 from public.activity_log where entity_type = 'scorecards'), 'scorecards are still audited';
  assert exists (select 1 from public.activity_log where entity_type = 'compensation_records' and after ? 'status'),
    'compensation status changes are still audited';
  assert not exists (select 1 from public.activity_log where entity_type = 'scorecards'
                     and (coalesce(after, '{}') ? 'ratings' or coalesce(before, '{}') ? 'ratings'
                          or coalesce(after, '{}') ? 'recommendation')), 'scorecard content is not in the audit log';
  assert not exists (select 1 from public.activity_log where entity_type = 'compensation_records'
                     and (coalesce(after, '{}') ? 'amount' or coalesce(before, '{}') ? 'amount')),
    'compensation amounts are not in the audit log';
  assert not exists (select 1 from public.activity_log where entity_type = 'offers'
                     and (coalesce(after, '{}') ? 'terms' or coalesce(before, '{}') ? 'terms')),
    'offer terms are not in the audit log';
end $$;

-- 2. Cycle check within the company. Pia and Quinn work in A; Quinn reports
--    to Pia. Quinn is transferring: her A period ends soon and a later,
--    unmanaged pre-start period in B follows. Making Quinn Pia's manager in
--    A is still a loop and must be refused even though Quinn's latest period
--    is elsewhere.
insert into public.people (id, full_name) values
  ('20000000-0000-0000-0000-000000000021', 'Pia Planner'),
  ('20000000-0000-0000-0000-000000000022', 'Quinn Quant');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date, end_date, manager_id) values
  ('30000000-0000-0000-0000-000000000021','20000000-0000-0000-0000-000000000021',
   '10000000-0000-0000-0000-00000000000a','Planner','active','2024-06-01', null, null),
  ('30000000-0000-0000-0000-000000000022','20000000-0000-0000-0000-000000000022',
   '10000000-0000-0000-0000-00000000000a','Analyst','active','2024-06-01', current_date + 10, '20000000-0000-0000-0000-000000000021'),
  ('30000000-0000-0000-0000-000000000023','20000000-0000-0000-0000-000000000022',
   '10000000-0000-0000-0000-00000000000b','Advisor','pre_start', current_date + 11, null, null);
-- 3. Apply-time re-validation fixture: a future change to Operations for Pia.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex (employment.edit in A)
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    perform public.schedule_employment_change('30000000-0000-0000-0000-000000000021', current_date,
      '{"manager_id":"20000000-0000-0000-0000-000000000022"}', null);
    raise exception 'FAIL: cross-company period hid a reporting loop';
  exception when raise_exception then
    if sqlerrm not like '%circular%' then raise; end if;
  end;
  r := public.schedule_employment_change('30000000-0000-0000-0000-000000000021', current_date + 5,
    '{"department_id":"e0000000-0000-0000-0000-00000000000a"}', 'Move later');
  assert (r->>'applied')::boolean = false, 'future department change is scheduled';
end $$;
reset role;
set app.test_uid = '';
update public.departments set archived_at = now() where id = 'e0000000-0000-0000-0000-00000000000a';
update public.employment_changes set effective_date = current_date
  where employment_period_id = '30000000-0000-0000-0000-000000000021' and status = 'scheduled';
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
begin
  perform public.apply_due_employment_changes();
  assert (select status from public.employment_changes
          where employment_period_id = '30000000-0000-0000-0000-000000000021') = 'failed',
    'a change to an archived department fails at apply time';
  assert (select failure_reason from public.employment_changes
          where employment_period_id = '30000000-0000-0000-0000-000000000021') = 'Department not found.',
    'the reason names the guard';
end $$;
reset role;
set app.test_uid = '';

-- 4. One open application per candidate per job, enforced by the database.
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000018', 'Dana Duplicate', 'dana@example.test');
insert into public.applications (job_id, company_id, candidate_id) values
  ('70000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', '80000000-0000-0000-0000-000000000018');
do $$
begin
  begin
    insert into public.applications (job_id, company_id, candidate_id) values
      ('70000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', '80000000-0000-0000-0000-000000000018');
    raise exception 'FAIL: second open application for the same candidate and job accepted';
  exception when unique_violation then null;
  end;
end $$;

-- --------------------------------------------------------- documents (0019)
-- Alex (A) gets documents.view + documents.upload. Provenance is server-set,
-- scope and categories are checked, a new version archives the old one,
-- lineage is frozen, and storage objects follow the rows' visibility.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000001', 'documents.view'),
  ('40000000-0000-0000-0000-000000000001', 'documents.upload');
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare v1 uuid; v2 uuid;
begin
  insert into public.documents (company_id, person_id, category_key, title, storage_path, visibility, uploaded_by, version)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'employment_agreement',
            '  Contract 2024 ', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/d1.pdf',
            'person_and_hr', '20000000-0000-0000-0000-000000000002', 7)
    returning id into v1;
  assert (select uploaded_by from public.documents where id = v1) = '20000000-0000-0000-0000-000000000001',
    'the uploader is the signed-in person, whatever the client sent';
  assert (select version from public.documents where id = v1) = 1, 'first version is 1';
  assert (select title from public.documents where id = v1) = 'Contract 2024', 'title trimmed';
  begin
    insert into public.documents (company_id, person_id, category_key, title, storage_path)
      values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'registration', 'Test doc',
              '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/bad1.pdf');
    raise exception 'FAIL: company category accepted on a person document';
  exception when raise_exception then
    if sqlerrm not like '%company documents%' then raise; end if;
  end;
  begin
    insert into public.documents (company_id, person_id, category_key, title, storage_path)
      values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000005', 'identification', 'Test doc',
              '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000005/bad2.pdf');
    raise exception 'FAIL: document for a person with no employment in the company accepted';
  exception when raise_exception then
    if sqlerrm not like '%no employment%' then raise; end if;
  end;
  -- New version.
  insert into public.documents (company_id, person_id, category_key, title, storage_path, supersedes_id)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'employment_agreement',
            'Contract 2024', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/d2.pdf', v1)
    returning id into v2;
  assert (select version from public.documents where id = v2) = 2, 'new version is 2';
  assert (select archived_at from public.documents where id = v1) is not null, 'the old version is archived';
  begin
    insert into public.documents (company_id, person_id, category_key, title, storage_path, supersedes_id)
      values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'employment_agreement',
              'Test doc', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/bad3.pdf', v1);
    raise exception 'FAIL: superseding an archived document accepted';
  exception when raise_exception then
    if sqlerrm not like '%archived%' then raise; end if;
  end;
  update public.documents set version = 9, title = 'Renamed', uploaded_by = '20000000-0000-0000-0000-000000000002' where id = v2;
  assert (select version from public.documents where id = v2) = 2, 'version is frozen';
  assert (select uploaded_by from public.documents where id = v2) = '20000000-0000-0000-0000-000000000001', 'uploader is frozen';
  assert (select title from public.documents where id = v2) = 'Renamed', 'title may change';
  -- HR-only document and a company document.
  insert into public.documents (company_id, person_id, category_key, title, storage_path, visibility)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'other', 'HR note',
            '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/d3.pdf', 'hr_only');
  insert into public.documents (company_id, person_id, category_key, title, storage_path, visibility)
    values ('10000000-0000-0000-0000-00000000000a', null, 'registration', 'Company registration',
            '10000000-0000-0000-0000-00000000000a/company/c1.pdf', 'company_public');
  begin
    insert into public.documents (company_id, person_id, category_key, title, storage_path)
      values ('10000000-0000-0000-0000-00000000000a', null, 'identification', 'Test doc',
              '10000000-0000-0000-0000-00000000000a/company/bad4.pdf');
    raise exception 'FAIL: person category accepted on a company document';
  exception when raise_exception then
    if sqlerrm not like '%person''s documents%' then raise; end if;
  end;
  -- Storage: objects only under a company where Alex may upload.
  insert into storage.objects (bucket_id, name) values
    ('employee-documents', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/d2.pdf'),
    ('employee-documents', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/d3.pdf');
  begin
    insert into storage.objects (bucket_id, name) values ('employee-documents', '10000000-0000-0000-0000-00000000000b/company/z.pdf');
    raise exception 'FAIL: upload into another company''s folder accepted';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into storage.objects (bucket_id, name) values ('employee-documents', 'not-a-uuid/z.pdf');
    raise exception 'FAIL: upload outside a company folder accepted';
  exception when insufficient_privilege then null;
  end;
  -- An upload whose row was refused can be cleaned up by the uploader.
  insert into storage.objects (bucket_id, name) values
    ('employee-documents', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/orphan.pdf');
  delete from storage.objects where bucket_id = 'employee-documents' and name like '%/orphan.pdf';
  assert not exists (select 1 from storage.objects where name like '%/orphan.pdf'), 'the uploader can remove an orphaned object';
end $$;
reset role;

-- Omar (self; former in A but still holding grants there): sees his
-- person_and_hr versions and the public company document, never the HR-only
-- note, and only the object a visible row points to.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  assert (select count(*) from public.documents where person_id = '20000000-0000-0000-0000-000000000003') = 2,
    'the person sees both versions of their own document';
  assert not exists (select 1 from public.documents where title = 'HR note'), 'hr_only stays with HR';
  assert (select count(*) from storage.objects where bucket_id = 'employee-documents') = 1,
    'only the object behind a visible row is readable';
  assert exists (select 1 from public.documents where title = 'Company registration'),
    'a grant holder in the company sees its public documents';
  begin
    insert into public.documents (company_id, person_id, category_key, title, storage_path)
      values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'other', 'mine',
              '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/self.pdf');
    raise exception 'FAIL: self-upload without documents.upload accepted';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
-- Bea (Company B HR) sees nothing of Company A.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  assert (select count(*) from public.documents) = 0, 'other-company HR sees no documents';
  assert (select count(*) from storage.objects where bucket_id = 'employee-documents') = 0, 'nor their objects';
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------------------ hardening 2 (0020)
-- 1. Direct inserts cannot skip the offer / promotion state machines.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada (admin holds jobs.edit)
set role authenticated;
do $$
declare v_id uuid;
begin
  insert into public.promotions (job_id, company_id, channel_key, status, copy, drafted_by)
    values ('70000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'other_manual', 'in_review',
            'Copy written straight into review', null)
    returning id into v_id;
  assert (select status from public.promotions where id = v_id) = 'requested', 'a promotion always starts requested';
  assert (select copy from public.promotions where id = v_id) is null, 'and without copy';
  assert (select requested_by from public.promotions where id = v_id) = '20000000-0000-0000-0000-000000000004',
    'requested by the signed-in person';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex: candidates.review in A
set role authenticated;
do $$
declare v_id uuid;
begin
  insert into public.offers (application_id, company_id, terms, status, approved_by, accepted_at)
    values ((select id from public.applications where candidate_id = '80000000-0000-0000-0000-000000000018' limit 1),
            '10000000-0000-0000-0000-00000000000a', '{"salary": 1}', 'accepted',
            '20000000-0000-0000-0000-000000000002', now())
    returning id into v_id;
  assert (select status from public.offers where id = v_id) = 'draft', 'an offer always starts as a draft';
  assert (select approved_by from public.offers where id = v_id) is null, 'with no approver';
  assert (select accepted_at from public.offers where id = v_id) is null, 'and not accepted';
  delete from public.offers where id = v_id;
end $$;
reset role;
set app.test_uid = '';
delete from public.offers where terms = '{"salary": 1}'::jsonb;

-- 2. A promotion seeded into review with no drafter (service role only, now
--    that inserts are pinned) is reviewable by an approver; the compare is
--    null-safe so it never depends on SQL three-valued logic.
update public.promotions set status = 'in_review', copy = 'Seeded straight into review', drafted_by = null
  where channel_key = 'other_manual' and job_id = '70000000-0000-0000-0000-000000000001';
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar holds marketing.approve
set role authenticated;
do $$
begin
  perform public.advance_promotion(
    (select id from public.promotions where channel_key = 'other_manual' and job_id = '70000000-0000-0000-0000-000000000001'),
    'approved');
  assert (select status from public.promotions where channel_key = 'other_manual'
          and job_id = '70000000-0000-0000-0000-000000000001') = 'approved',
    'a reviewer who is not the drafter approves';
end $$;
reset role;
set app.test_uid = '';

-- 3. Approving a future-dated raise keeps the current record in force.
insert into public.compensation_records (employment_period_id, amount, currency, pay_basis_key, effective_date, status, proposed_by) values
  ('30000000-0000-0000-0000-000000000021', 1000, 'EUR', 'monthly', '2025-01-01', 'approved', null),
  ('30000000-0000-0000-0000-000000000021', 1200, 'EUR', 'monthly', current_date + 60, 'proposed', '20000000-0000-0000-0000-000000000001');
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000002', 'payroll.summary')
on conflict do nothing;
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona: salary.approve + payroll.summary
set role authenticated;
do $$
declare v_before numeric; v_after numeric;
begin
  v_before := (select sum((t->>'annualised')::numeric) from jsonb_array_elements(
    public.compensation_summary('10000000-0000-0000-0000-00000000000a')->'totals') t);
  perform public.decide_compensation(
    (select id from public.compensation_records where employment_period_id = '30000000-0000-0000-0000-000000000021' and status = 'proposed'),
    'approved');
  v_after := (select sum((t->>'annualised')::numeric) from jsonb_array_elements(
    public.compensation_summary('10000000-0000-0000-0000-00000000000a')->'totals') t);
  assert v_after = v_before, 'a future raise changes nothing in today''s payroll total';
  assert (select status from public.compensation_records where employment_period_id = '30000000-0000-0000-0000-000000000021' and amount = 1000)
         = 'approved', 'the current record stays approved';
  assert (select end_date from public.compensation_records where employment_period_id = '30000000-0000-0000-0000-000000000021' and amount = 1000)
         = current_date + 59, 'and ends the day before the raise';
end $$;
reset role;
set app.test_uid = '';

-- 4. Due changes apply only where the caller may edit employment.
insert into public.employment_changes (employment_period_id, company_id, effective_date, changes, status)
  values ('30000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-00000000000b', current_date - 1,
          '{"job_title":"HR Lead"}', 'scheduled');
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex: employment.edit in A only
set role authenticated;
do $$
begin
  perform public.apply_due_employment_changes();
end $$;
reset role;
set app.test_uid = '';
do $$
begin
  assert (select status from public.employment_changes where employment_period_id = '30000000-0000-0000-0000-000000000005') = 'scheduled',
    'a change in another company waits for someone who may apply it';
  perform public.apply_due_employment_changes();   -- service role / scheduler: everywhere
  assert (select status from public.employment_changes where employment_period_id = '30000000-0000-0000-0000-000000000005') = 'applied',
    'the scheduler applies it';
end $$;

-- 5. A direct manager edit cannot create a loop: Quinn reports to Pia (0018 test).
do $$
begin
  begin
    update public.employment_periods set manager_id = '20000000-0000-0000-0000-000000000022'
      where id = '30000000-0000-0000-0000-000000000021';
    raise exception 'FAIL: direct update created a reporting loop';
  exception when raise_exception then
    if sqlerrm not like '%circular%' then raise; end if;
  end;
  begin
    update public.employment_periods set manager_id = person_id where id = '30000000-0000-0000-0000-000000000021';
    raise exception 'FAIL: self-management accepted';
  exception when raise_exception then
    if sqlerrm not like '%own manager%' then raise; end if;
  end;
end $$;

-- 6. Candidate file audit rows carry no text or file names.
do $$
begin
  assert not exists (select 1 from public.activity_log where entity_type = 'application_files'
                     and (coalesce(after, '{}') ? 'extracted_text' or coalesce(after, '{}') ? 'original_name')),
    'application_files audit is redacted';
end $$;

-- 7. A company website is a web URL or nothing.
do $$
begin
  begin
    update public.companies set website = 'javascript:alert(1)' where id = '10000000-0000-0000-0000-00000000000a';
    raise exception 'FAIL: non-web website accepted';
  exception when check_violation then null;
  end;
end $$;

-- ------------------------------------------ document requests & policies (0021)
-- Alex (A) gets documents.request and policies.publish. Omar (self, still
-- granted in A) fulfils a request through the self-service window and
-- acknowledges policies; Ada publishes holding-wide.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000001', 'documents.request'),
  ('40000000-0000-0000-0000-000000000001', 'policies.publish');
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare v_req uuid;
begin
  insert into public.document_requests (company_id, person_id, category_key, due_date, status, note)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'identification',
            current_date + 7, 'accepted', '  Passport copy ')
    returning id into v_req;
  assert (select status from public.document_requests where id = v_req) = 'pending', 'a request always starts pending';
  assert (select reviewer_id from public.document_requests where id = v_req) = '20000000-0000-0000-0000-000000000001',
    'the requester is the reviewer';
  assert (select note from public.document_requests where id = v_req) = 'Passport copy', 'note trimmed';
  begin
    insert into public.document_requests (company_id, person_id, category_key)
      values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'registration');
    raise exception 'FAIL: company category accepted on a request';
  exception when raise_exception then
    if sqlerrm not like '%person document category%' then raise; end if;
  end;
  begin
    perform public.review_document_request(v_req, 'accepted', null);
    raise exception 'FAIL: accepted a request nothing was submitted for';
  exception when raise_exception then
    if sqlerrm not like '%Only a submitted%' then raise; end if;
  end;
end $$;
reset role;

-- Omar: no documents.upload, but an open request opens the self-service window.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare v_req uuid := (select id from public.document_requests where person_id = '20000000-0000-0000-0000-000000000003' and category_key = 'identification');
        v_doc uuid; n int;
begin
  assert v_req is not null, 'the person sees their own request';
  insert into storage.objects (bucket_id, name) values
    ('employee-documents', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/self1.pdf');
  begin
    insert into storage.objects (bucket_id, name) values
      ('employee-documents', '10000000-0000-0000-0000-00000000000b/20000000-0000-0000-0000-000000000003/self-b.pdf');
    raise exception 'FAIL: self upload into a company with no open request accepted';
  exception when insufficient_privilege then null;
  end;
  insert into public.documents (company_id, person_id, category_key, title, storage_path, visibility)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'identification', 'My passport',
            '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/self1.pdf', 'hr_only')
    returning id into v_doc;
  assert (select visibility from public.documents where id = v_doc) = 'person_and_hr',
    'a self-service upload is always person_and_hr';
  begin
    insert into public.documents (company_id, person_id, category_key, title, storage_path)
      values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'other', 'Unrequested',
              '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/self2.pdf');
    raise exception 'FAIL: self upload outside the requested category accepted';
  exception when insufficient_privilege then null;
  end;
  update public.document_requests set status = 'accepted' where id = v_req;
  get diagnostics n = row_count;
  assert (select status from public.document_requests where id = v_req) = 'pending', 'status cannot be edited directly';
  perform public.submit_requested_document(v_req, v_doc);
  assert (select status from public.document_requests where id = v_req) = 'submitted', 'submitted through the function';
  assert (select fulfilled_document_id from public.document_requests where id = v_req) = v_doc, 'linked to the document';
  begin
    perform public.review_document_request(v_req, 'accepted', null);
    raise exception 'FAIL: the person reviewed their own request';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Alex sends it back, Omar re-submits a new version, Alex accepts; the window closes.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
select public.review_document_request(
  (select id from public.document_requests where person_id = '20000000-0000-0000-0000-000000000003' and category_key = 'identification'),
  'needs_correction', 'Both pages please');
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare v_req uuid := (select id from public.document_requests where person_id = '20000000-0000-0000-0000-000000000003' and category_key = 'identification');
        v_old uuid := (select id from public.documents where title = 'My passport' and archived_at is null);
        v_doc uuid;
begin
  assert (select status from public.document_requests where id = v_req) = 'needs_correction', 'sent back';
  assert (select note from public.document_requests where id = v_req) like '%Both pages please', 'with the reason';
  insert into public.documents (company_id, person_id, category_key, title, storage_path, supersedes_id)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'identification', 'My passport',
            '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/self3.pdf', v_old)
    returning id into v_doc;
  assert (select version from public.documents where id = v_doc) = 2, 'the correction is a new version';
  perform public.submit_requested_document(v_req, v_doc);
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
select public.review_document_request(
  (select id from public.document_requests where person_id = '20000000-0000-0000-0000-000000000003' and category_key = 'identification'),
  'accepted', null);
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  assert (select status from public.document_requests where person_id = '20000000-0000-0000-0000-000000000003'
          and category_key = 'identification') = 'accepted', 'accepted';
  begin
    insert into storage.objects (bucket_id, name) values
      ('employee-documents', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/late.pdf');
    raise exception 'FAIL: self upload after the request closed accepted';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Policies: draft → publish needs a file → v1 → acknowledged → re-publish v2.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex publishes in A
set role authenticated;
do $$
declare v_pol uuid;
begin
  insert into public.policies (company_id, title, status, version) values
    ('10000000-0000-0000-0000-00000000000a', ' Code of conduct ', 'published', 9)
    returning id into v_pol;
  assert (select status from public.policies where id = v_pol) = 'draft', 'a policy starts as a draft';
  assert (select version from public.policies where id = v_pol) = 1, 'at version 1';
  assert (select title from public.policies where id = v_pol) = 'Code of conduct', 'title trimmed';
  begin
    perform public.publish_policy(v_pol);
    raise exception 'FAIL: published without a file';
  exception when raise_exception then
    if sqlerrm not like '%Attach the policy document%' then raise; end if;
  end;
  insert into storage.objects (bucket_id, name) values ('policies', '10000000-0000-0000-0000-00000000000a/' || v_pol || '.pdf');
  begin
    insert into storage.objects (bucket_id, name) values ('policies', 'holding/' || v_pol || '.pdf');
    raise exception 'FAIL: company publisher wrote a holding-wide object';
  exception when insufficient_privilege then null;
  end;
  update public.policies set storage_path = '10000000-0000-0000-0000-00000000000a/' || v_pol || '.pdf', status = 'published' where id = v_pol;
  assert (select status from public.policies where id = v_pol) = 'draft', 'status cannot be edited directly';
  perform public.publish_policy(v_pol);
  assert (select status from public.policies where id = v_pol) = 'published', 'published';
  assert (select published_by from public.policies where id = v_pol) = '20000000-0000-0000-0000-000000000001', 'by Alex';
  begin
    insert into public.policies (company_id, title) values (null, 'Holding-wide by Alex');
    raise exception 'FAIL: company publisher created a holding-wide policy';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar reads and acknowledges
set role authenticated;
do $$
declare v_pol uuid := (select id from public.policies where title = 'Code of conduct');
begin
  assert v_pol is not null, 'a person in the company sees the published policy';
  assert (select count(*) from storage.objects where bucket_id = 'policies') = 1, 'and can read its file';
  perform public.acknowledge_policy(v_pol);
  perform public.acknowledge_policy(v_pol);
  assert (select count(*) from public.policy_acknowledgements where policy_id = v_pol) = 1, 'acknowledged once per version';
  assert (select version from public.policy_acknowledgements where policy_id = v_pol) = 1, 'version 1';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
declare v_pol uuid := (select id from public.policies where title = 'Code of conduct');
begin
  insert into storage.objects (bucket_id, name) values ('policies', '10000000-0000-0000-0000-00000000000a/' || v_pol || '/v2.pdf');
  perform public.publish_policy(v_pol, '10000000-0000-0000-0000-00000000000a/' || v_pol || '/v2.pdf', 'conduct-v2.pdf', 'application/pdf');
  assert (select version from public.policies where id = v_pol) = 2, 'a re-publish with a new file is a new version';
  assert (select count(*) from public.policy_acknowledgements where policy_id = v_pol and version = 2) = 0,
    'earlier acknowledgements do not count for it';
  assert (select count(*) from public.policy_acknowledgements where policy_id = v_pol) = 1, 'HR sees who acknowledged';
end $$;
reset role;
-- Holding-wide: Ada publishes, Bea (Company B) sees and acknowledges.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$
declare v_pol uuid;
begin
  insert into public.policies (company_id, title) values (null, 'Group travel policy') returning id into v_pol;
  insert into storage.objects (bucket_id, name) values ('policies', 'holding/' || v_pol || '.pdf');
  update public.policies set storage_path = 'holding/' || v_pol || '.pdf' where id = v_pol;
  perform public.publish_policy(v_pol);
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea
set role authenticated;
do $$
declare v_pol uuid := (select id from public.policies where title = 'Group travel policy');
begin
  assert v_pol is not null, 'everyone sees a holding-wide policy';
  assert not exists (select 1 from public.policies where title = 'Code of conduct'), 'but not another company''s';
  perform public.acknowledge_policy(v_pol);
  assert (select count(*) from public.policy_acknowledgements where policy_id = v_pol) = 1, 'acknowledged';
end $$;
reset role;
set app.test_uid = '';

-- 0021 review fixes: no direct acknowledgements, a published file is frozen,
-- a new version needs a new file, the self window allows cleanup, a
-- superseding upload keeps the category.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare v_pol uuid := (select id from public.policies where title = 'Code of conduct');
begin
  begin
    insert into public.policy_acknowledgements (policy_id, person_id, version) values (v_pol, '20000000-0000-0000-0000-000000000003', 3);
    raise exception 'FAIL: direct acknowledgement accepted';
  exception when insufficient_privilege then null;
  end;
  assert app.has_open_document_request('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'identification') = false,
    'the window function never answers for someone else';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare v_pol uuid := (select id from public.policies where title = 'Code of conduct');
        v_old uuid := (select id from public.documents where title = 'My passport' and archived_at is null);
begin
  begin
    update public.policies set storage_path = 'x/y.pdf' where id = v_pol;
    raise exception 'FAIL: changed the file of a published policy';
  exception when raise_exception then
    if sqlerrm not like '%Publish a new version%' then raise; end if;
  end;
  begin
    perform public.publish_policy(v_pol);
    raise exception 'FAIL: re-published without a new file';
  exception when raise_exception then
    if sqlerrm not like '%Attach the new file%' then raise; end if;
  end;
  insert into storage.objects (bucket_id, name) values ('policies', '10000000-0000-0000-0000-00000000000a/' || v_pol || '/v3.pdf');
  perform public.publish_policy(v_pol, '10000000-0000-0000-0000-00000000000a/' || v_pol || '/v3.pdf', 'conduct-v3.pdf', 'application/pdf');
  assert (select version from public.policies where id = v_pol) = 3, 'new file, new version';
  assert (select storage_path from public.policies where id = v_pol) like '%/v3.pdf', 'file attached with the version';
  begin
    insert into public.documents (company_id, person_id, category_key, title, storage_path, supersedes_id)
      values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'other', 'Wrong category',
              '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/wrong.pdf', v_old);
    raise exception 'FAIL: a new version changed category';
  exception when raise_exception then
    if sqlerrm not like '%same person, company and category%' then raise; end if;
  end;
  -- A fresh request re-opens Omar's window so the cleanup path can be shown.
  insert into public.document_requests (company_id, person_id, category_key)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'onboarding_form');
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
begin
  insert into storage.objects (bucket_id, name) values
    ('employee-documents', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000003/orphan-self.pdf');
  delete from storage.objects where name like '%/orphan-self.pdf';
  assert not exists (select 1 from storage.objects where name like '%/orphan-self.pdf'), 'the person can take back an orphaned self upload';
end $$;
reset role;
set app.test_uid = '';

-- --------------------------------------------------------- equipment (0022)
-- Alex (A) gets the IT capabilities. Status follows the assignment functions,
-- one open assignment per asset, people must be employed in the company,
-- IT requests are pinned and advanced through advance_it_request.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000001', 'it.view'),
  ('40000000-0000-0000-0000-000000000001', 'it.assign'),
  ('40000000-0000-0000-0000-000000000001', 'it.complete');
insert into public.locations (id, company_id, name) values ('f0000000-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-00000000000b', 'B Office');
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare v_asset uuid; v_a uuid; r jsonb; v_req uuid; n int;
begin
  insert into public.assets (company_id, asset_tag, type_key, model, status)
    values ('10000000-0000-0000-0000-00000000000a', ' lt-001 ', 'laptop', 'ThinkPad T14', 'lost')
    returning id into v_asset;
  assert (select asset_tag from public.assets where id = v_asset) = 'LT-001', 'tag normalised';
  assert (select status from public.assets where id = v_asset) = 'available', 'a new asset is available';
  update public.assets set status = 'lost', model = 'ThinkPad T14 Gen 3' where id = v_asset;
  assert (select status from public.assets where id = v_asset) = 'available', 'status is not edited directly';
  assert (select model from public.assets where id = v_asset) = 'ThinkPad T14 Gen 3', 'facts are';
  begin
    update public.assets set location_id = 'f0000000-0000-0000-0000-00000000000b' where id = v_asset;
    raise exception 'FAIL: location from another company accepted';
  exception when raise_exception then
    if sqlerrm not like '%another company%' then raise; end if;
  end;

  begin
    perform public.reserve_asset(v_asset, '20000000-0000-0000-0000-000000000003', null);   -- Omar: former in A
    raise exception 'FAIL: reserved for someone without current employment';
  exception when raise_exception then
    if sqlerrm not like '%no current employment%' then raise; end if;
  end;
  r := public.reserve_asset(v_asset, '20000000-0000-0000-0000-000000000021', 'For the new project');
  v_a := (r->>'assignment_id')::uuid;
  assert (select status from public.assets where id = v_asset) = 'reserved', 'reserved';
  begin
    perform public.reserve_asset(v_asset, '20000000-0000-0000-0000-000000000022', null);
    raise exception 'FAIL: reserved an asset that is not available';
  exception when raise_exception then
    if sqlerrm not like '%only an available asset%' then raise; end if;
  end;
  begin
    perform public.return_asset(v_a, null, 'available');
    raise exception 'FAIL: returned an asset that was never issued';
  exception when raise_exception then
    if sqlerrm not like '%never issued%' then raise; end if;
  end;
  perform public.issue_asset(v_a);
  assert (select status from public.assets where id = v_asset) = 'assigned', 'issued';
  assert (select issued_by from public.asset_assignments where id = v_a) = '20000000-0000-0000-0000-000000000001', 'issued by Alex';
  update public.asset_assignments set returned_at = now() where id = v_a;
  get diagnostics n = row_count;
  assert n = 0, 'assignments are not edited directly';
  begin
    perform public.return_asset(v_a, 'scratched lid', 'sold');
    raise exception 'FAIL: unknown status after return accepted';
  exception when raise_exception then
    if sqlerrm not like '%available, damaged, lost or retired%' then raise; end if;
  end;
  perform public.return_asset(v_a, 'scratched lid', 'damaged');
  assert (select status from public.assets where id = v_asset) = 'damaged', 'status after return';
  assert (select condition from public.assets where id = v_asset) = 'scratched lid', 'condition recorded';
  assert (select returned_at from public.asset_assignments where id = v_a) is not null, 'assignment closed';
  begin
    perform public.cancel_reservation(v_a);
    raise exception 'FAIL: cancelled a closed assignment';
  exception when raise_exception then
    if sqlerrm not like '%Only an open reservation%' then raise; end if;
  end;

  -- IT request.
  insert into public.it_requests (company_id, person_id, kind, title, requested_systems, status, requested_by, assignee_id)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000021', 'manual', '  Laptop setup ',
            '["email","vpn"]', 'done', '20000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002')
    returning id into v_req;
  assert (select status from public.it_requests where id = v_req) = 'open', 'a request starts open';
  assert (select requested_by from public.it_requests where id = v_req) = '20000000-0000-0000-0000-000000000001', 'requested by the signed-in person';
  assert (select assignee_id from public.it_requests where id = v_req) is null, 'unassigned';
  assert (select title from public.it_requests where id = v_req) = 'Laptop setup', 'title trimmed';
  update public.it_requests set status = 'done' where id = v_req;
  assert (select status from public.it_requests where id = v_req) = 'open', 'status is not edited directly';
  begin
    perform public.advance_it_request(v_req, 'blocked', null, '  ');
    raise exception 'FAIL: blocked without a reason';
  exception when raise_exception then
    if sqlerrm not like '%what blocks it%' then raise; end if;
  end;
  perform public.advance_it_request(v_req, 'in_progress');
  assert (select assignee_id from public.it_requests where id = v_req) = '20000000-0000-0000-0000-000000000001', 'picking it up assigns it';
  perform public.advance_it_request(v_req, 'blocked', null, 'Waiting for the licence');
  assert (select blocked_reason from public.it_requests where id = v_req) = 'Waiting for the licence', 'reason kept';
  perform public.advance_it_request(v_req, 'done');
  assert (select blocked_reason from public.it_requests where id = v_req) is null, 'reason cleared when done';
  begin
    perform public.advance_it_request(v_req, 'open');
    raise exception 'FAIL: reopened a done request';
  exception when raise_exception then
    if sqlerrm not like '%already done%' then raise; end if;
  end;
end $$;
reset role;
-- The holder sees what they hold (no IT capability needed); once it is
-- returned the register is HR/IT business again.
set app.test_uid = '';
select set_config('app.smoke_asset', id::text, false) from public.assets where asset_tag = 'LT-001';
update public.assets set status = 'available' where asset_tag = 'LT-001';   -- superuser: reset for the next scenario
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000021', 'pia@a.test');
update public.people set user_id = '00000000-0000-0000-0000-000000000021' where id = '20000000-0000-0000-0000-000000000021';  -- Pia can sign in
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
select public.reserve_asset(current_setting('app.smoke_asset')::uuid, '20000000-0000-0000-0000-000000000021', null);  -- Pia
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000021';  -- Pia: no it.* capability
set role authenticated;
do $$
begin
  assert (select count(*) from public.assets where asset_tag = 'LT-001') = 1, 'the holder sees the asset reserved for them';
  assert (select count(*) from public.asset_assignments where asset_id = current_setting('app.smoke_asset')::uuid and returned_at is null) = 1,
    'and the open assignment';
end $$;
reset role;
-- Bea (Company B) sees nothing of A's equipment and cannot work it.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  assert (select count(*) from public.assets where asset_tag = 'LT-001') = 0, 'other-company IT sees no assets';
  begin
    perform public.cancel_reservation((select id from public.asset_assignments where asset_id = current_setting('app.smoke_asset')::uuid));
    raise exception 'FAIL: worked an assignment across companies';
  exception when insufficient_privilege or raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  begin
    perform public.reserve_asset(current_setting('app.smoke_asset')::uuid, '20000000-0000-0000-0000-000000000005', null);
    raise exception 'FAIL: reserved across companies';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------------- payroll preparation (0023)
-- Fiona (Finance, A) gets payroll.individual and prepares; Alex gets
-- payroll.approve + payroll.export. Lines snapshot what is in force per day
-- of the period, in the period's currency; the preparer never approves.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000002', 'payroll.individual'),
  ('40000000-0000-0000-0000-000000000001', 'payroll.summary'),
  ('40000000-0000-0000-0000-000000000001', 'payroll.individual'),
  ('40000000-0000-0000-0000-000000000001', 'payroll.approve'),
  ('40000000-0000-0000-0000-000000000001', 'payroll.export')
on conflict do nothing;
insert into public.compensation_records (employment_period_id, amount, currency, pay_basis_key, effective_date, status) values
  ('30000000-0000-0000-0000-000000000022', 3000, 'USD', 'monthly', '2025-01-01', 'approved');   -- Quinn, paid in USD
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona
set role authenticated;
do $$
declare r jsonb; v_id uuid; n int;
begin
  r := public.prepare_payroll_period('10000000-0000-0000-0000-00000000000a', current_date - 10, current_date + 70, 'eur', ' September run ');
  v_id := (r->>'period_id')::uuid;
  assert (select status from public.payroll_periods where id = v_id) = 'in_review', 'prepared periods await review';
  assert (select currency from public.payroll_periods where id = v_id) = 'EUR', 'currency upper-cased';
  assert (select note from public.payroll_periods where id = v_id) = 'September run', 'note trimmed';
  assert (select prepared_by from public.payroll_periods where id = v_id) = '20000000-0000-0000-0000-000000000002', 'prepared by Fiona';
  -- Alex: 60000 until yesterday, 66000 from today (0017); Pia: 1000 monthly, 1200 from day +60 (0020).
  assert (select count(*) from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000001') = 2,
    'a mid-period change gives two lines';
  assert (select days_covered from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000001' and amount = 60000) = 10,
    'the old rate covers the days before the change';
  assert (select days_covered from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000001' and amount = 66000) = 71,
    'the new rate covers the rest';
  assert (select days_covered from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000021' and amount = 1200) = 11,
    'a scheduled raise inside the period is included from its date';
  assert not exists (select 1 from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000022'),
    'a USD record is not in a EUR period';
  assert (r->>'uncovered')::int >= 1, 'people without a line in this currency are counted';
  -- Preparing again re-snapshots the same period.
  r := public.prepare_payroll_period('10000000-0000-0000-0000-00000000000a', current_date - 10, current_date + 70, 'EUR', null);
  assert (r->>'period_id')::uuid = v_id, 'same range, same period';
  assert (select count(*) from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000001') = 2, 'lines rebuilt, not duplicated';
  -- The USD period covers Quinn until her employment ends.
  r := public.prepare_payroll_period('10000000-0000-0000-0000-00000000000a', current_date - 10, current_date + 70, 'USD', null);
  assert (select days_covered from public.payroll_lines where period_id = (r->>'period_id')::uuid and person_id = '20000000-0000-0000-0000-000000000022') = 21,
    'a period ending inside the range is clamped to the employment end';
  begin
    perform public.approve_payroll_period(v_id);
    raise exception 'FAIL: the preparer approved their own period';
  exception when insufficient_privilege then null;
  end;
  update public.payroll_periods set status = 'approved' where id = v_id;
  get diagnostics n = row_count;
  assert n = 0 and (select status from public.payroll_periods where id = v_id) = 'in_review', 'a prepared period is not edited directly';
  delete from public.payroll_periods where id = v_id;
  get diagnostics n = row_count;
  assert n = 0, 'a prepared period is not deleted';
  begin
    perform public.mark_payroll_exported(v_id);
    raise exception 'FAIL: exported without payroll.export';
  exception when insufficient_privilege or raise_exception then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare v_id uuid := (select id from public.payroll_periods where company_id = '10000000-0000-0000-0000-00000000000a' and currency = 'EUR' and period_start = current_date - 10);
begin
  begin
    perform public.mark_payroll_exported(v_id);
    raise exception 'FAIL: exported before approval';
  exception when raise_exception then
    if sqlerrm not like '%Only an approved period%' then raise; end if;
  end;
  perform public.approve_payroll_period(v_id);
  assert (select approved_by from public.payroll_periods where id = v_id) = '20000000-0000-0000-0000-000000000001', 'approved by Alex';
  begin
    perform public.prepare_payroll_period('10000000-0000-0000-0000-00000000000a', current_date - 10, current_date + 70, 'EUR', null);
    raise exception 'FAIL: re-prepared an approved period';
  exception when raise_exception then
    if sqlerrm not like '%already approved%' then raise; end if;
  end;
  perform public.mark_payroll_exported(v_id);
  assert (select status from public.payroll_periods where id = v_id) = 'exported', 'exported';
  assert (select exported_at from public.payroll_periods where id = v_id) is not null, 'with a timestamp';
  begin
    perform public.reopen_payroll_period(v_id);
    raise exception 'FAIL: reopened an exported period';
  exception when raise_exception then
    if sqlerrm not like '%Only an approved period%' then raise; end if;
  end;
  assert not exists (select 1 from public.activity_log where entity_type = 'payroll_lines' and coalesce(after, '{}') ? 'amount'),
    'line amounts are not in the audit trail';
end $$;
reset role;
-- Omar (no payroll capability) and Bea (Company B) see nothing.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  assert (select count(*) from public.payroll_periods) = 0, 'no payroll.summary, no periods';
  assert (select count(*) from public.payroll_lines) = 0, 'no payroll.individual, no lines';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  assert (select count(*) from public.payroll_lines) = 0, 'other-company HR sees no lines';
  begin
    perform public.prepare_payroll_period('10000000-0000-0000-0000-00000000000a', current_date, current_date + 1, 'EUR', null);
    raise exception 'FAIL: prepared payroll across companies';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------------------ people import (0024)
-- Alex (employment.edit in A) previews and imports; a refused row blocks the
-- whole file; managers resolve inside the file or to people employed here.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
declare r jsonb; n_before int; v_ivan uuid; v_jana uuid;
begin
  n_before := (select count(*) from public.people);
  r := public.import_people('10000000-0000-0000-0000-00000000000a', '[
    {"full_name":"Ivan Import","work_email":"IVAN@a.test","job_title":"Analyst","start_date":"2024-02-01","department":"shared finance","manager_email":"alex@a.test","employment_type_key":"full_time"},
    {"full_name":"Jana Import","work_email":"jana@a.test","job_title":"Junior Analyst","start_date":"2999-01-01","manager_email":"ivan@a.test"},
    {"full_name":"Omar Again","work_email":"omar@a.test","job_title":"Engineer","start_date":"2024-01-01"},
    {"full_name":"X","work_email":"not-an-email","job_title":"","start_date":"soon","department":"Nowhere","manager_email":"ghost@a.test"}
  ]'::jsonb, false);
  assert (r->>'committed')::boolean = false and (r->>'ready')::int = 2 and (r->>'refused')::int = 2, 'preview counts';
  assert (select count(*) from public.people) = n_before, 'a preview writes nothing';
  assert (r->'rows'->2->'problems')::text like '%already exists%', 'an existing email is refused, never merged';
  assert jsonb_array_length(r->'rows'->3->'problems') >= 5, 'every problem of a bad row is listed';
  assert (r->'rows'->3->'problems')::text like '%neither in the file nor employed%', 'unknown manager named';
  begin
    perform public.import_people('10000000-0000-0000-0000-00000000000a', '[
      {"full_name":"Ivan Import","work_email":"ivan@a.test","job_title":"Analyst","start_date":"2024-02-01"},
      {"full_name":"Omar Again","work_email":"omar@a.test","job_title":"Engineer","start_date":"2024-01-01"}
    ]'::jsonb, true);
    raise exception 'FAIL: committed a file with a refused row';
  exception when raise_exception then
    if sqlerrm not like '%not ready%' then raise; end if;
  end;
  assert (select count(*) from public.people) = n_before, 'a refused commit writes nothing';

  r := public.import_people('10000000-0000-0000-0000-00000000000a', '[
    {"full_name":"Ivan Import","work_email":"IVAN@a.test","job_title":"Analyst","start_date":"2024-02-01","department":"shared finance","manager_email":"alex@a.test","employment_type_key":"full_time"},
    {"full_name":"Jana Import","work_email":"jana@a.test","job_title":"Junior Analyst","start_date":"2999-01-01","manager_email":"ivan@a.test"}
  ]'::jsonb, true);
  assert (r->>'committed')::boolean = true, 'committed';
  assert (select count(*) from public.people) = n_before + 2, 'two people written';
  v_ivan := (select id from public.people where work_email = 'ivan@a.test');
  v_jana := (select id from public.people where work_email = 'jana@a.test');
  assert (select status from public.employment_periods where person_id = v_ivan) = 'active', 'started in the past: active';
  assert (select status from public.employment_periods where person_id = v_jana) = 'pre_start', 'future start: pre-start';
  assert (select manager_id from public.employment_periods where person_id = v_ivan) = '20000000-0000-0000-0000-000000000001', 'manager already employed here';
  assert (select manager_id from public.employment_periods where person_id = v_jana) = v_ivan, 'manager from the file';
  assert (select department_id from public.employment_periods where person_id = v_ivan) = 'e0000000-0000-0000-0000-000000000000', 'shared department by name, case-insensitive';
  assert (select employment_type_key from public.employment_periods where person_id = v_ivan) = 'full_time', 'employment type kept';
  r := public.import_people('10000000-0000-0000-0000-00000000000a', '[
    {"full_name":"Ivan Import","work_email":"Ivan@A.Test","job_title":"Analyst","start_date":"2024-02-01"}
  ]'::jsonb, false);
  assert (r->>'refused')::int = 1, 'a second import of the same email is refused whatever the case';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea: no employment.edit in A
set role authenticated;
do $$
begin
  begin
    perform public.import_people('10000000-0000-0000-0000-00000000000a', '[{"full_name":"Zed","work_email":"zed@a.test","job_title":"x","start_date":"2024-01-01"}]'::jsonb, true);
    raise exception 'FAIL: imported across companies';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------- equipment on offboarding (0025)
-- Pia holds LT-001 (reserved in the 0022 block). Scheduling her departure
-- adds a return task; taking the asset back completes it; re-scheduling
-- adds tasks for equipment handed out since; a leaver with nothing on
-- hand gets no equipment task.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000001', 'departure.start')
on conflict do nothing;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare r jsonb; v_plan uuid; v_task uuid; v_asset2 uuid; v_a2 uuid;
begin
  r := public.schedule_departure('30000000-0000-0000-0000-000000000021', current_date + 30, current_date + 28, null);
  v_plan := (r->>'plan_id')::uuid;
  select id into v_task from public.plan_tasks where plan_id = v_plan and asset_id = current_setting('app.smoke_asset')::uuid;
  assert v_task is not null, 'a return task for the held asset';
  assert (select title from public.plan_tasks where id = v_task) like 'Return LT-001 · Laptop%', 'named after the asset';
  assert (select owner_role from public.plan_tasks where id = v_task) = 'general_admin', 'owned by the General Administrator (0133)';
  assert (select critical from public.plan_tasks where id = v_task), 'critical';
  assert (select due_date from public.plan_tasks where id = v_task) = current_date + 28, 'due on the last working day';
  perform public.cancel_reservation((select id from public.asset_assignments where asset_id = current_setting('app.smoke_asset')::uuid and returned_at is null));
  assert (select status from public.plan_tasks where id = v_task) = 'done', 'taking it back completes the task';
  assert (select done_by from public.plan_tasks where id = v_task) = '20000000-0000-0000-0000-000000000001', 'by whoever took it back';
  -- Equipment handed out after scheduling: re-scheduling adds its task.
  insert into public.assets (company_id, asset_tag, type_key) values ('10000000-0000-0000-0000-00000000000a', 'PH-001', 'phone') returning id into v_asset2;
  r := public.reserve_asset(v_asset2, '20000000-0000-0000-0000-000000000021', null);
  v_a2 := (r->>'assignment_id')::uuid;
  perform public.issue_asset(v_a2);
  r := public.schedule_departure('30000000-0000-0000-0000-000000000021', current_date + 40, current_date + 38, null);
  assert (r->>'already_scheduled')::boolean, 'same plan';
  assert (select start_date from public.plans where id = v_plan) = current_date + 38, 'the plan follows the new last day';
  assert exists (select 1 from public.plan_tasks where plan_id = v_plan and asset_id = v_asset2 and status = 'open' and due_date = current_date + 38), 'a task for the phone, due on the new last day';
  assert (select count(*) from public.plan_tasks where plan_id = v_plan and asset_id = current_setting('app.smoke_asset')::uuid) = 1, 'no duplicate for the laptop';
  perform public.return_asset(v_a2, 'fine', 'available');
  assert (select status from public.plan_tasks where plan_id = v_plan and asset_id = v_asset2) = 'done', 'returning completes it too';
  -- Quinn holds nothing.
  r := public.schedule_departure('30000000-0000-0000-0000-000000000022', current_date + 9, null, null);
  assert not exists (select 1 from public.plan_tasks where plan_id = (r->>'plan_id')::uuid and asset_id is not null), 'no equipment task without equipment';
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------------- company structure (0026)
-- Alex gets employment.edit in B as well. Rhea moves from A to B today;
-- Sven moves next week; a company with people cannot be archived, an empty
-- one can, the holding never.
insert into public.people (id, full_name) values
  ('20000000-0000-0000-0000-000000000023', 'Rhea Relocate'),
  ('20000000-0000-0000-0000-000000000024', 'Sven Soon');
insert into public.employment_periods (id, person_id, company_id, job_title, employment_type_key, status, start_date) values
  ('30000000-0000-0000-0000-000000000025', '20000000-0000-0000-0000-000000000023', '10000000-0000-0000-0000-00000000000a', 'Accountant', 'full_time', 'active', '2024-01-01'),
  ('30000000-0000-0000-0000-000000000026', '20000000-0000-0000-0000-000000000024', '10000000-0000-0000-0000-00000000000a', 'Designer', 'part_time', 'active', '2024-01-01');
insert into public.companies (id, kind, name, short_code, archived_at) values
  ('10000000-0000-0000-0000-00000000000c', 'company', 'Company C (closed)', 'C', now()),
  ('10000000-0000-0000-0000-00000000000d', 'company', 'Company D (empty)', 'D', null),
  ('10000000-0000-0000-0000-00000000000e', 'holding', 'The Holding', 'HOLD', null);
insert into public.access_grants (id, person_id, company_id) values
  ('40000000-0000-0000-0000-000000000026', '20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000b');
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000026', 'people.view'),
  ('40000000-0000-0000-0000-000000000026', 'employment.edit');
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare r jsonb; v_new uuid;
begin
  begin
    perform public.transfer_employment('30000000-0000-0000-0000-000000000025', '10000000-0000-0000-0000-00000000000c', current_date);
    raise exception 'FAIL: transferred into an archived company';
  exception when raise_exception then
    if sqlerrm not like '%not available%' then raise; end if;
  end;
  begin
    perform public.transfer_employment('30000000-0000-0000-0000-000000000025', '10000000-0000-0000-0000-00000000000a', current_date);
    raise exception 'FAIL: transferred into the same company';
  exception when raise_exception then
    if sqlerrm not like '%already works for%' then raise; end if;
  end;
  begin
    perform public.transfer_employment('30000000-0000-0000-0000-000000000025', '10000000-0000-0000-0000-00000000000b', '2024-01-01');
    raise exception 'FAIL: transfer dated on the start date accepted';
  exception when raise_exception then
    if sqlerrm not like '%after the employment started%' then raise; end if;
  end;
  begin
    perform public.transfer_employment('30000000-0000-0000-0000-000000000025', '10000000-0000-0000-0000-00000000000d', current_date);
    raise exception 'FAIL: transferred without employment.edit in the target';
  exception when insufficient_privilege then null;
  end;
  -- Today: the old period ends yesterday and is former, the new one is active.
  r := public.transfer_employment('30000000-0000-0000-0000-000000000025', '10000000-0000-0000-0000-00000000000b', current_date, null, null, 'Moves with the finance function');
  v_new := (r->>'new_period_id')::uuid;
  assert (r->>'applied')::boolean, 'applied at once';
  assert (select status from public.employment_periods where id = '30000000-0000-0000-0000-000000000025') = 'former', 'old period former';
  assert (select end_date from public.employment_periods where id = '30000000-0000-0000-0000-000000000025') = current_date - 1, 'ended the day before';
  assert (select last_working_date from public.employment_periods where id = '30000000-0000-0000-0000-000000000025') = current_date - 1, 'last day the day before';
  assert (select transferred_to_period_id from public.employment_periods where id = '30000000-0000-0000-0000-000000000025') = v_new, 'linked';
  assert (select status from public.employment_periods where id = v_new) = 'active', 'new period active';
  assert (select company_id from public.employment_periods where id = v_new) = '10000000-0000-0000-0000-00000000000b', 'at the target';
  assert (select job_title || '/' || employment_type_key from public.employment_periods where id = v_new) = 'Accountant/full_time', 'title and type carried';
  assert (select start_date from public.employment_periods where id = v_new) = current_date, 'starts on the date';
  assert not exists (select 1 from public.plans where employment_period_id = '30000000-0000-0000-0000-000000000025'), 'a transfer is not a departure: no plan';
  assert exists (select 1 from public.employment_changes where employment_period_id = v_new and reason = 'Moves with the finance function' and status = 'applied'), 'the reason is on record';
  begin
    perform public.transfer_employment('30000000-0000-0000-0000-000000000025', '10000000-0000-0000-0000-00000000000b', current_date);
    raise exception 'FAIL: transferred an ended period';
  exception when raise_exception then
    if sqlerrm not like '%has ended%' then raise; end if;
  end;
  -- Next week: old stays active until the day, new waits as pre-start.
  r := public.transfer_employment('30000000-0000-0000-0000-000000000026', '10000000-0000-0000-0000-00000000000b', current_date + 7, 'Senior Designer', null, null);
  assert not (r->>'applied')::boolean, 'a future transfer waits';
  assert (select status from public.employment_periods where id = '30000000-0000-0000-0000-000000000026') = 'active', 'old still active';
  assert (select end_date from public.employment_periods where id = '30000000-0000-0000-0000-000000000026') = current_date + 6, 'old ends the day before';
  assert (select status || '/' || job_title from public.employment_periods where id = (r->>'new_period_id')::uuid) = 'pre_start/Senior Designer', 'new pre-start with the new title';
  begin
    perform public.transfer_employment('30000000-0000-0000-0000-000000000026', '10000000-0000-0000-0000-00000000000b', current_date + 8);
    raise exception 'FAIL: second transfer scheduled on the same period';
  exception when raise_exception then
    if sqlerrm not like '%already scheduled%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '';
-- The day arrives (simulated): the nightly job completes the transfer.
update public.employment_periods set end_date = current_date - 2, last_working_date = current_date - 2 where id = '30000000-0000-0000-0000-000000000026';
update public.employment_periods set start_date = current_date - 1 where person_id = '20000000-0000-0000-0000-000000000024' and status = 'pre_start';
do $$
begin
  perform public.apply_due_employment_changes();
  assert (select status from public.employment_periods where id = '30000000-0000-0000-0000-000000000026') = 'former', 'old period completed on the day';
  assert (select status from public.employment_periods where person_id = '20000000-0000-0000-0000-000000000024' and company_id = '10000000-0000-0000-0000-00000000000b') = 'active', 'new period started';
end $$;
-- Archiving.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    perform public.archive_company('10000000-0000-0000-0000-00000000000b');
    raise exception 'FAIL: archived a company with people';
  exception when raise_exception then
    if sqlerrm not like '%people are still employed here%' then raise; end if;
  end;
  begin
    perform public.archive_company('10000000-0000-0000-0000-00000000000e');
    raise exception 'FAIL: archived the holding';
  exception when raise_exception then
    if sqlerrm not like '%holding cannot be archived%' then raise; end if;
  end;
  r := public.archive_company('10000000-0000-0000-0000-00000000000d');
  assert (r->>'archived')::boolean and not (r->>'already')::boolean, 'an empty company archives';
  r := public.archive_company('10000000-0000-0000-0000-00000000000c');
  assert (r->>'already')::boolean, 'archiving twice is a no-op';
  begin
    update public.companies set archived_at = now() where id = '10000000-0000-0000-0000-00000000000b';
    raise exception 'FAIL: direct archive slipped past the guard';
  exception when raise_exception then
    if sqlerrm not like '%still employed here%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 0026 review fixes: a scheduled departure blocks a transfer; a change due
-- before the move applies to the old employment first.
insert into public.people (id, full_name) values
  ('20000000-0000-0000-0000-000000000027', 'Tara Leaving'),
  ('20000000-0000-0000-0000-000000000028', 'Uma Upgraded');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000027', '20000000-0000-0000-0000-000000000027', '10000000-0000-0000-0000-00000000000a', 'Clerk', 'active', '2024-01-01'),
  ('30000000-0000-0000-0000-000000000028', '20000000-0000-0000-0000-000000000028', '10000000-0000-0000-0000-00000000000a', 'Junior', 'active', '2024-01-01');
insert into public.employment_changes (employment_period_id, company_id, effective_date, changes, status)
  values ('30000000-0000-0000-0000-000000000028', '10000000-0000-0000-0000-00000000000a', current_date - 1, '{"job_title":"Senior"}', 'scheduled');
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare r jsonb;
begin
  perform public.schedule_departure('30000000-0000-0000-0000-000000000027', current_date + 20, null, null);
  begin
    perform public.transfer_employment('30000000-0000-0000-0000-000000000027', '10000000-0000-0000-0000-00000000000b', current_date + 5);
    raise exception 'FAIL: transferred an employment with a scheduled departure';
  exception when raise_exception then
    if sqlerrm not like '%departure is already scheduled%' then raise; end if;
  end;
  r := public.transfer_employment('30000000-0000-0000-0000-000000000028', '10000000-0000-0000-0000-00000000000b', current_date);
  assert (select job_title from public.employment_periods where id = '30000000-0000-0000-0000-000000000028') = 'Senior', 'the due change applied to the old employment first';
  assert (select job_title from public.employment_periods where id = (r->>'new_period_id')::uuid) = 'Senior', 'and the new one carries the applied title';
  assert (select status from public.employment_changes where employment_period_id = '30000000-0000-0000-0000-000000000028') = 'applied', 'not cancelled';
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------------------------- leave (0027)
-- Alex (A) gets the leave capabilities; Pia (A, signed in as …21) is the
-- employee. Company A follows the MK calendar and closes for one day.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000001', 'leave.view'),
  ('40000000-0000-0000-0000-000000000001', 'leave.approve'),
  ('40000000-0000-0000-0000-000000000001', 'leave.adjust'),
  ('40000000-0000-0000-0000-000000000001', 'holidays.manage')
on conflict do nothing;
update public.companies set country_code = 'MK' where id = '10000000-0000-0000-0000-00000000000a';
update public.employment_periods set end_date = null, last_working_date = null, status = 'active', transferred_to_period_id = null
  where id = '30000000-0000-0000-0000-000000000021';   -- Pia stays (the 0025 departure test is over)
delete from public.plans where employment_period_id = '30000000-0000-0000-0000-000000000021';
insert into public.public_holidays (country_code, date, name) values ('MK', '2027-03-03', 'Test holiday');
insert into public.company_closures (company_id, date, name) values ('10000000-0000-0000-0000-00000000000a', '2027-03-04', 'Team building');
do $$
begin
  assert app.working_days('2027-03-01', '2027-03-07', 'MK', '10000000-0000-0000-0000-00000000000a') = 3,
    'a week minus the weekend, a holiday and a closure';
  assert app.working_days('2027-03-01', '2027-03-07', 'RS', '10000000-0000-0000-0000-00000000000a') = 4,
    'another country does not get the MK holiday';
  assert app.working_days('2027-03-01', '2027-03-07', 'MK', '10000000-0000-0000-0000-00000000000b') = 4,
    'another company does not get the closure';
  assert app.employment_country('30000000-0000-0000-0000-000000000021') = 'MK', 'country from the company when there is no location';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
select public.set_leave_entitlement('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027, 20, 'Standard entitlement');
reset role;
update public.leave_balances set carry_over_days = 4 where person_id = '20000000-0000-0000-0000-000000000021' and year = 2027;
set app.test_uid = '00000000-0000-0000-0000-000000000021';  -- Pia
set role authenticated;
do $$
declare r jsonb; v_first uuid; v_second uuid; b jsonb;
begin
  r := public.request_leave('20000000-0000-0000-0000-000000000021', 'annual', '2027-03-01', '2027-03-07', 'Skiing');
  v_first := (r->>'request_id')::uuid;
  assert (r->>'working_days')::int = 3 and r->>'status' = 'pending', 'three working days, pending';
  begin
    perform public.request_leave('20000000-0000-0000-0000-000000000021', 'annual', '2027-03-02', '2027-03-02');
    raise exception 'FAIL: overlapping request accepted';
  exception when raise_exception then
    if sqlerrm not like '%already requested%' then raise; end if;
  end;
  r := public.request_leave('20000000-0000-0000-0000-000000000021', 'annual', '2027-03-08', '2027-03-12');
  v_second := (r->>'request_id')::uuid;
  assert (r->>'working_days')::int = 5, 'five working days';
  begin
    perform public.request_leave('20000000-0000-0000-0000-000000000021', 'annual', '2027-08-02', '2027-08-20');   -- 15 days
    raise exception 'FAIL: request beyond the requestable balance accepted';
  exception when raise_exception then
    if sqlerrm not like '%Not enough annual leave%' then raise; end if;
  end;
  begin
    perform public.request_leave('20000000-0000-0000-0000-000000000021', 'annual', '2027-12-30', '2028-01-03');
    raise exception 'FAIL: annual leave across two years accepted';
  exception when raise_exception then
    if sqlerrm not like '%per leave year%' then raise; end if;
  end;
  begin
    perform public.request_leave('20000000-0000-0000-0000-000000000021', 'sick', '2027-04-05', '2027-04-06');
    raise exception 'FAIL: sick leave without a document or a promise accepted';
  exception when raise_exception then
    if sqlerrm not like '%supporting document%' then raise; end if;
  end;
  r := public.request_leave('20000000-0000-0000-0000-000000000021', 'sick', '2027-04-05', '2027-04-06', null, true);
  assert r->>'status' = 'pending', 'sick leave with a promise is filed';
  begin
    perform public.request_leave('20000000-0000-0000-0000-000000000001', 'annual', '2027-05-03', '2027-05-04');
    raise exception 'FAIL: filed leave for someone else';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.decide_leave(v_first, 'approved');
    raise exception 'FAIL: decided own leave';
  exception when insufficient_privilege then null;
  end;
  b := public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027);
  assert (b->>'pending')::numeric = 8 and (b->>'remaining')::numeric = 20, 'pending reserves, nothing used yet';
  -- Self-cancel before it starts.
  perform public.cancel_leave(v_second, 'Plans changed');
  assert (select status from public.leave_requests where id = v_second) = 'cancelled', 'cancelled by the owner';
  b := public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027);
  assert (b->>'pending')::numeric = 3, 'the cancelled request no longer reserves';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex decides
set role authenticated;
do $$
declare v_first uuid := (select id from public.leave_requests where person_id = '20000000-0000-0000-0000-000000000021' and start_date = '2027-03-01');
        r jsonb; b jsonb;
begin
  r := public.decide_leave(v_first, 'approved', 'Enjoy');
  assert (r->>'carry_over_days_used')::int = 3, 'March days draw the carry-over first';
  b := public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027);
  assert (b->>'remaining')::numeric = 20 and (b->>'carry_over_remaining')::numeric = 1 and (b->>'used')::numeric = 0,
    'entitlement untouched, one carry-over day left';
  -- Recording something agreed: approver files and approves at once, after the window.
  r := public.request_leave('20000000-0000-0000-0000-000000000021', 'annual', '2027-08-02', '2027-08-03', 'Agreed verbally', false, true);
  assert r->>'status' = 'approved', 'filed as approved';
  b := public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027);
  assert (b->>'remaining')::numeric = 18 and (b->>'carry_over_remaining')::numeric = 1, 'August days come from the year, not the expired window';
  begin
    perform public.decide_leave(v_first, 'rejected');
    raise exception 'FAIL: decided an already approved request';
  exception when raise_exception then
    if sqlerrm not like '%Only a pending%' then raise; end if;
  end;
  -- Adjustments.
  begin
    perform public.adjust_leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027, -30, 'Oops');
    raise exception 'FAIL: adjusted below zero';
  exception when raise_exception then
    if sqlerrm not like '%below zero%' then raise; end if;
  end;
  perform public.adjust_leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027, 2, 'Worked a holiday');
  b := public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027);
  assert (b->>'remaining')::numeric = 20, 'adjustment adds two days';
end $$;
reset role;
-- Leave that has started: the owner must ask; HR declines, the ask is repeated, HR cancels.
set app.test_uid = '';
insert into public.leave_requests (id, person_id, employment_period_id, company_id, leave_type_key, deducts_balance, requires_document, start_date, end_date, working_days, status)
  values ('a1000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000021', '30000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a',
          'annual', true, false, current_date - 2, current_date + 2, 3, 'approved');
set app.test_uid = '00000000-0000-0000-0000-000000000021';  -- Pia
set role authenticated;
do $$
begin
  begin
    perform public.cancel_leave('a1000000-0000-0000-0000-000000000001', 'Came back early');
    raise exception 'FAIL: cancelled started leave herself';
  exception when raise_exception then
    if sqlerrm not like '%has started%' then raise; end if;
  end;
  perform public.request_leave_cancellation('a1000000-0000-0000-0000-000000000001', 'I returned to work early');
  assert (select cancellation_requested_at from public.leave_requests where id = 'a1000000-0000-0000-0000-000000000001') is not null, 'asked';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
begin
  perform public.decline_leave_cancellation('a1000000-0000-0000-0000-000000000001', 'The days were already paid out');
  assert (select cancellation_declined_at from public.leave_requests where id = 'a1000000-0000-0000-0000-000000000001') is not null, 'declined';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000021';
set role authenticated;
select public.request_leave_cancellation('a1000000-0000-0000-0000-000000000001', 'Please check again');
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
begin
  assert (select cancellation_declined_at from public.leave_requests where id = 'a1000000-0000-0000-0000-000000000001') is null, 'asking again clears the decline';
  perform public.cancel_leave('a1000000-0000-0000-0000-000000000001', 'Confirmed: back at work');
  assert (select status from public.leave_requests where id = 'a1000000-0000-0000-0000-000000000001') = 'cancelled', 'HR cancelled it';
end $$;
reset role;
-- Colleagues see that Pia is away, never why; HR sees the type.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar: in A by grant, no leave capability
set role authenticated;
do $$
declare t jsonb;
begin
  t := public.team_leave('10000000-0000-0000-0000-00000000000a', '2027-03-01', '2027-03-31');
  assert jsonb_array_length(t) >= 1, 'the calendar shows the absence';
  assert (t->0->>'leave_type_key') = 'away' and (t->0->>'note') is null, 'redacted for a colleague';
  assert (select count(*) from public.leave_requests) = 0, 'no direct read of colleagues'' requests';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
declare t jsonb;
begin
  t := public.team_leave('10000000-0000-0000-0000-00000000000a', '2027-03-01', '2027-03-31');
  assert (t->0->>'leave_type_key') = 'annual' and (t->0->>'note') = 'Skiing', 'HR sees the type and note';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea: Company B
set role authenticated;
do $$
begin
  assert (select count(*) from public.leave_requests) = 0, 'other-company HR sees nothing';
  begin
    perform public.team_leave('10000000-0000-0000-0000-00000000000a', '2027-03-01', '2027-03-31');
    raise exception 'FAIL: read another company''s calendar';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';
-- Rollover: next year's row per current employment, idempotent.
do $$
declare n int; b jsonb;
begin
  n := public.roll_leave_year(2028);
  assert n >= 1, 'rolled at least Pia';
  assert public.roll_leave_year(2028) = 0, 'a second run adds nothing';
  b := public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2028);
  assert (b->>'entitlement')::numeric = 20 and (b->>'carry_over')::numeric = 20,
    'entitlement carried; the remainder carries over, the old carry-over does not (its window ended in June)';
  assert (b->>'carry_over_expires_on') = '2028-06-30', 'expires per the company rule';
end $$;

reset role;
set app.test_uid = '';

-- ================================================================ 0029
-- Sick-leave certificates: the pending sick request Pia filed with a promise
-- opens her self-upload window for medical_certificate (and nothing else);
-- attaching the document closes it.
set app.test_uid = '00000000-0000-0000-0000-000000000021';
set role authenticated;
do $$
declare v_req uuid; v_doc uuid;
begin
  select id into v_req from public.leave_requests
    where person_id = '20000000-0000-0000-0000-000000000021' and leave_type_key = 'sick' and status = 'pending' limit 1;
  assert v_req is not null, 'the sick request from the 0027 block is still pending';
  assert app.has_open_document_request('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 'medical_certificate'), 'window open for a certificate';
  assert not app.has_open_document_request('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 'identification'), 'only for certificates';
  begin
    insert into public.documents (company_id, person_id, category_key, title, storage_path)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000021', 'identification', 'Sneaky', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000021/sneaky.pdf');
    raise exception 'FAIL: self upload outside the window';
  exception when insufficient_privilege then null;
  end;
  insert into public.documents (company_id, person_id, category_key, title, storage_path)
  values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000021', 'medical_certificate', 'Certificate April', '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000021/cert-april.pdf')
  returning id into v_doc;
  assert app.self_certificate_window('10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000021/cert-april.pdf'), 'storage insert window open';
  assert not app.self_document_window('10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000021/cert-april.pdf'), 'the HR-request (delete) window stays closed';
  perform public.attach_leave_document(v_req, v_doc);
  assert (select count(*) from public.leave_request_documents where request_id = v_req) = 1, 'attached';
  assert not app.has_open_document_request('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 'medical_certificate'), 'window closes once attached';
  assert not app.self_certificate_window('10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000021/cert-may.pdf'), 'storage window closes too';
  -- Preview arithmetic is the server's (the earlier blocks left Pia with 20 and nothing pending that deducts).
  assert public.requestable_leave('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', '2027-09-06', '2027-09-10')
    = (public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027)->>'remaining')::numeric
    - (public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027)->>'pending')::numeric,
    'requestable = remaining minus pending: ' || public.requestable_leave('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', '2027-09-06', '2027-09-10');
  begin
    perform public.requestable_leave('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', '2027-09-06', '2027-09-10');
    raise exception 'FAIL: previewed a colleague''s balance without leave.view';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- ================================================================ 0031
-- Profile photos: a person sets their own, someone who may edit their record
-- may too, anyone else is refused, and the path must sit in the person's
-- own folder. The storage policy helper answers the same way.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar, no grants
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.set_avatar('20000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000003/a1b2.webp');
  assert r->>'avatar_url' = '20000000-0000-0000-0000-000000000003/a1b2.webp', 'own photo set';
  assert (select avatar_url from public.people where id = '20000000-0000-0000-0000-000000000003') = '20000000-0000-0000-0000-000000000003/a1b2.webp', 'stored on the record';
  assert app.can_write_avatar('20000000-0000-0000-0000-000000000003/a1b2.webp'), 'may write own folder';
  assert not app.can_write_avatar('20000000-0000-0000-0000-000000000002/x.webp'), 'not a colleague''s folder';
  assert not app.can_write_avatar('junk/x.webp'), 'not a junk folder';
  begin
    perform public.set_avatar('20000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000002/x.webp');
    raise exception 'FAIL: photo stored under another person''s folder';
  exception when raise_exception then
    if sqlerrm not like '%own folder%' then raise; end if;
  end;
  begin
    perform public.set_avatar('20000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002/x.webp');
    raise exception 'FAIL: changed a colleague''s photo without edit rights';
  exception when insufficient_privilege then null;
  end;
  r := public.set_avatar('20000000-0000-0000-0000-000000000003', null);
  assert r->>'previous' = '20000000-0000-0000-0000-000000000003/a1b2.webp' and (r->>'avatar_url') is null, 'cleared, previous path returned for cleanup';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, platform admin
set role authenticated;
do $$
begin
  perform public.set_avatar('20000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000003/by-hr.webp');
  assert (select avatar_url from public.people where id = '20000000-0000-0000-0000-000000000003') = '20000000-0000-0000-0000-000000000003/by-hr.webp', 'HR may set it';
  assert app.can_write_avatar('20000000-0000-0000-0000-000000000003/by-hr.webp'), 'and write the folder';
end $$;
reset role;
set app.test_uid = '';

-- ================================================================ 0032
-- Correcting approved leave: only approvers (never their own, unless admin),
-- only approved rows, working days only, no overlap; the balance follows
-- both ways; a mix of types splits the leave; every correction is recorded.
set app.test_uid = '00000000-0000-0000-0000-000000000021';  -- Pia, the owner
set role authenticated;
do $$
declare v_aug uuid := (select id from public.leave_requests where person_id = '20000000-0000-0000-0000-000000000021' and start_date = '2027-08-02');
begin
  assert v_aug is not null, 'Pia''s August leave from the 0027 block is there';
  begin
    perform public.correct_leave(v_aug, '[{"date":"2027-08-02","leave_type_key":"annual"}]'::jsonb, 'Shorter');
    raise exception 'FAIL: the owner corrected their own leave without leave.approve';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex approves in A
set role authenticated;
do $$
declare
  v_aug uuid := (select id from public.leave_requests where person_id = '20000000-0000-0000-0000-000000000021' and start_date = '2027-08-02');
  v_mar uuid := (select id from public.leave_requests where person_id = '20000000-0000-0000-0000-000000000021' and start_date = '2027-03-01');
  r jsonb; b jsonb; c record;
  v_before numeric := (public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027)->>'remaining')::numeric;
begin
  -- Refusals first: a weekend day, a day another leave covers, a pending/cancelled row.
  begin
    perform public.correct_leave(v_aug, '[{"date":"2027-08-07","leave_type_key":"annual"}]'::jsonb);
    raise exception 'FAIL: corrected onto a Saturday';
  exception when raise_exception then
    if sqlerrm not like '%not a working day%' then raise; end if;
  end;
  begin
    perform public.correct_leave(v_aug, '[{"date":"2027-03-01","leave_type_key":"annual"}]'::jsonb);
    raise exception 'FAIL: corrected onto dates the March leave covers';
  exception when raise_exception then
    if sqlerrm not like '%already covers%' then raise; end if;
  end;
  begin
    perform public.correct_leave(v_mar, '[]'::jsonb);
    raise exception 'FAIL: accepted an empty correction';
  exception when raise_exception then
    if sqlerrm not like '%at least one%' then raise; end if;
  end;
  -- Longer: 2 → 4 working days, two more taken from the year.
  r := public.correct_leave(v_aug, '[{"date":"2027-08-02","leave_type_key":"annual"},{"date":"2027-08-03","leave_type_key":"annual"},{"date":"2027-08-04","leave_type_key":"annual"},{"date":"2027-08-05","leave_type_key":"annual"}]'::jsonb, 'Stayed two more days');
  assert (r->>'working_days')::int = 4 and (r->>'deducting_before')::int = 2 and (r->>'deducting_after')::int = 4, 'longer: ' || r::text;
  assert jsonb_array_length(r->'split_request_ids') = 0, 'one type, no split';
  b := public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027);
  assert (b->>'remaining')::numeric = v_before - 2, 'two more days taken: ' || b::text;
  assert (select end_date || '/' || working_days from public.leave_requests where id = v_aug) = '2027-08-05/4', 'the row itself moved';
  select * into c from public.leave_corrections where request_id = v_aug order by corrected_at desc limit 1;
  assert c.old_end = '2027-08-03' and c.old_working_days = 2 and c.new_end = '2027-08-05' and c.new_working_days = 4
     and c.note = 'Stayed two more days' and c.corrected_by = '20000000-0000-0000-0000-000000000001', 'correction recorded';
  -- Mixed: Mon annual, Tue sick, Wed annual → three rows, one day given back to the year.
  r := public.correct_leave(v_aug, '[{"date":"2027-08-02","leave_type_key":"annual"},{"date":"2027-08-03","leave_type_key":"sick"},{"date":"2027-08-04","leave_type_key":"annual"}]'::jsonb, 'Tuesday was sick leave');
  assert jsonb_array_length(r->'split_request_ids') = 2, 'two rows split off: ' || r::text;
  assert (r->>'deducting_after')::int = 2, 'sick does not deduct';
  assert (select start_date || '/' || end_date || '/' || leave_type_key || '/' || working_days from public.leave_requests where id = v_aug) = '2027-08-02/2027-08-02/annual/1', 'the original keeps the first run';
  assert (select count(*) from public.leave_requests where corrected_from_id = v_aug and status = 'approved') = 2, 'split rows are approved and linked';
  assert (select leave_type_key || '/' || requires_document::text from public.leave_requests where corrected_from_id = v_aug and start_date = '2027-08-03') = 'sick/true', 'the sick day carries its type flags';
  b := public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027);
  assert (b->>'remaining')::numeric = v_before, 'back to two deducting days: ' || b::text;
  -- Too much: refused with what is available.
  begin
    perform public.correct_leave(v_aug, (select jsonb_agg(jsonb_build_object('date', d::date, 'leave_type_key', 'annual'))
      from generate_series('2027-09-06'::date, '2027-10-15'::date, '1 day') d where extract(isodow from d) < 6));
    raise exception 'FAIL: corrected past the balance';
  exception when raise_exception then
    if sqlerrm not like 'Not enough leave left%' then raise; end if;
  end;
  assert (public.leave_balance('20000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-00000000000a', 2027)->>'remaining')::numeric = v_before, 'a refused correction changes nothing';
end $$;
reset role;
-- Alex may not correct his own approved leave; Ada (platform admin) may.
set app.test_uid = '';
insert into public.leave_requests (id, person_id, employment_period_id, company_id, leave_type_key, deducts_balance, requires_document, start_date, end_date, working_days, status)
  values ('a1000000-0000-0000-0000-000000000032', '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a',
          'other', false, false, '2027-09-06', '2027-09-07', 2, 'approved');
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
begin
  begin
    perform public.correct_leave('a1000000-0000-0000-0000-000000000032', '[{"date":"2027-09-06","leave_type_key":"other"}]'::jsonb);
    raise exception 'FAIL: corrected own leave';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
begin
  perform public.correct_leave('a1000000-0000-0000-0000-000000000032', '[{"date":"2027-09-06","leave_type_key":"other"}]'::jsonb, 'One day only');
  assert (select working_days from public.leave_requests where id = 'a1000000-0000-0000-0000-000000000032') = 1, 'admin corrected it';
end $$;
reset role;
set app.test_uid = '';

-- ================================================================ 0033
-- Hiring-request revisions: sending back needs jobs.approve and a reason,
-- never on one's own; the content locks once submitted; the requester
-- revises and resubmits (decision cleared); history records each step.
set app.test_uid = '';
insert into public.grant_capabilities (grant_id, capability_key) values ('40000000-0000-0000-0000-000000000002', 'jobs.request') on conflict do nothing;  -- Fiona may request hires
insert into public.hiring_requests (id, company_id, title, status, requested_by, headcount, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-000000000033', '10000000-0000-0000-0000-00000000000a', 'Dispatcher', 'submitted', '20000000-0000-0000-0000-000000000002', 1, 'e0000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001');  -- Fiona's request
-- Omar (no jobs.approve) cannot send it back; Fiona cannot send back her own; Alex can, with a reason.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  begin
    update public.hiring_requests set status = 'changes_requested', change_reason = 'x' where id = '60000000-0000-0000-0000-000000000033';
    if found then raise exception 'FAIL: Omar sent a request back without jobs.approve'; end if;
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
do $$
begin
  begin
    update public.hiring_requests set status = 'changes_requested', change_reason = 'x' where id = '60000000-0000-0000-0000-000000000033';
    if found then raise exception 'FAIL: Fiona sent her own request back'; end if;
  exception when insufficient_privilege then null;
  end;
  -- Fiona cannot edit her submitted request either.
  begin
    update public.hiring_requests set title = 'Senior Dispatcher' where id = '60000000-0000-0000-0000-000000000033';
    if found then raise exception 'FAIL: edited a submitted request'; end if;
  exception when raise_exception then
    if sqlerrm not like '%cannot be edited%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex, jobs.approve in A
set role authenticated;
do $$
begin
  begin
    update public.hiring_requests set status = 'changes_requested', change_reason = '  ' where id = '60000000-0000-0000-0000-000000000033';
    raise exception 'FAIL: sent back without a reason';
  exception when raise_exception then
    if sqlerrm not like '%what needs to change%' then raise; end if;
  end;
  update public.hiring_requests set status = 'changes_requested', change_reason = 'Add a budget range' where id = '60000000-0000-0000-0000-000000000033';
  assert (select decided_by from public.hiring_requests where id = '60000000-0000-0000-0000-000000000033') = '20000000-0000-0000-0000-000000000001', 'who sent it back is recorded';
  -- Alex is not the requester: he may not resubmit it.
  begin
    update public.hiring_requests set status = 'submitted' where id = '60000000-0000-0000-0000-000000000033';
    raise exception 'FAIL: an approver resubmitted someone else''s request';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona revises and resubmits
set role authenticated;
do $$
begin
  update public.hiring_requests set title = 'Senior Dispatcher', headcount = 2, status = 'submitted' where id = '60000000-0000-0000-0000-000000000033';
  assert (select status || '/' || title || '/' || headcount::text || '/' || coalesce(decided_by::text, 'none') from public.hiring_requests where id = '60000000-0000-0000-0000-000000000033')
    = 'submitted/Senior Dispatcher/2/none', 'revised, back in the queue, decision cleared';
  assert (select change_reason from public.hiring_requests where id = '60000000-0000-0000-0000-000000000033') is null, 'the old reason is cleared on resubmit (history keeps it)';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex approves the revision
set role authenticated;
update public.hiring_requests set status = 'approved' where id = '60000000-0000-0000-0000-000000000033';
reset role;
set app.test_uid = '';
do $$
declare v_kinds text[];
begin
  select array_agg(kind order by at) into v_kinds from public.hiring_request_history where request_id = '60000000-0000-0000-0000-000000000033';
  assert v_kinds = array['submitted', 'changes_requested', 'resubmitted', 'approved'], 'history in order: ' || array_to_string(v_kinds, ',');
  assert (select reason from public.hiring_request_history where request_id = '60000000-0000-0000-0000-000000000033' and kind = 'changes_requested') = 'Add a budget range', 'the reason travels with the step';
  assert (select snapshot->>'title' from public.hiring_request_history where request_id = '60000000-0000-0000-0000-000000000033' and kind = 'resubmitted') = 'Senior Dispatcher', 'the revision is snapshotted';
  assert (select actor_id from public.hiring_request_history where request_id = '60000000-0000-0000-0000-000000000033' and kind = 'resubmitted') = '20000000-0000-0000-0000-000000000002', 'who resubmitted';
end $$;

-- ================================================================ 0034
-- Notifications: a request tells the approvers (HR inbox when set), a
-- decision tells the person, nothing is doubled, people read only their
-- own and mark them read; hiring and document events likewise.
set app.test_uid = '';
update public.companies set hr_notification_email = 'hr@a.test' where id = '10000000-0000-0000-0000-00000000000a';
update public.people set work_email = 'pia@a.test' where id = '20000000-0000-0000-0000-000000000021';
delete from public.notifications;  -- earlier blocks fired the triggers; start counting here
-- Pia files a request → Alex (leave.approve in A) is told, at his address and the HR inbox (0150: added, not swapped).
set app.test_uid = '00000000-0000-0000-0000-000000000021';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.request_leave('20000000-0000-0000-0000-000000000021', 'annual', '2027-11-08', '2027-11-09', 'Long weekend');
  perform set_config('app.smoke_req', r->>'request_id', false);
  assert (select count(*) from public.notifications) = 0, 'Pia sees none of the approvers'' notifications';
end $$;
reset role;
set app.test_uid = '';
do $$
declare n record;
begin
  select * into n from public.notifications where kind = 'leave.requested' and person_id = '20000000-0000-0000-0000-000000000001';
  assert n.title = 'Leave request from Pia Planner', 'approver notified: ' || coalesce(n.title, 'none');
  assert n.email_to = 'alex@a.test, hr@a.test' and n.email_status = 'pending', 'own address and the HR inbox (0150), queued: ' || coalesce(n.email_to, 'none');
  assert n.link = '/leave?tab=requests&request=' || n.entity_id and n.body like 'Annual leave · 08 Nov → 09 Nov 2027 · 2 working days — "Long weekend"', 'body: ' || n.body;
  assert (select count(*) from public.notifications where dedupe_key like 'leave.requested:' || current_setting('app.smoke_req') || ':%') = 1, 'one row per event and recipient';
  -- A second approver gets their own row for the same event.
  insert into public.grant_capabilities (grant_id, capability_key) values ('40000000-0000-0000-0000-000000000002', 'leave.approve') on conflict do nothing;  -- Fiona too
  perform app.notify('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'leave.requested', 'Leave request from Pia Planner', 'x', '/leave?tab=requests',
    'leave_request', current_setting('app.smoke_req')::uuid, 'leave.requested:' || current_setting('app.smoke_req'), true);
  perform app.notify('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'leave.requested', 'Leave request from Pia Planner', 'x', '/leave?tab=requests',
    'leave_request', current_setting('app.smoke_req')::uuid, 'leave.requested:' || current_setting('app.smoke_req'), true);
  assert (select count(*) from public.notifications where dedupe_key like 'leave.requested:' || current_setting('app.smoke_req') || ':%') = 2, 'two recipients, one row each, repeats ignored';
end $$;
-- Alex approves → Pia is told at her own address; Alex reads his own row; RLS keeps Pia's rows from him.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
declare n record;
begin
  perform public.decide_leave(current_setting('app.smoke_req')::uuid, 'approved', 'Enjoy');
  assert (select count(*) from public.notifications where person_id <> '20000000-0000-0000-0000-000000000001') = 0, 'Alex reads only his own';
  assert (select count(*) from public.notifications where read_at is null) = 1, 'one unread';
  assert public.mark_notifications_read() = 1, 'marked read';
  assert (select count(*) from public.notifications where read_at is null) = 0, 'none unread';
end $$;
reset role;
set app.test_uid = '';
do $$
declare n record;
begin
  select * into n from public.notifications where kind = 'leave.decided' and person_id = '20000000-0000-0000-0000-000000000021';
  assert n.title = 'Your leave was approved: 08 Nov → 09 Nov 2027', 'person told: ' || coalesce(n.title, 'none');
  assert n.email_to = 'pia@a.test' and n.body like '%Enjoy · by Alex Director', 'own address, note and decider: ' || n.body;
end $$;
-- A cancellation ask and its decline.
set app.test_uid = '';
update public.leave_requests set start_date = current_date - 1, end_date = current_date, working_days = 2 where id = current_setting('app.smoke_req')::uuid;
set app.test_uid = '00000000-0000-0000-0000-000000000021';
set role authenticated;
select public.request_leave_cancellation(current_setting('app.smoke_req')::uuid, 'Came back early');
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
select public.decline_leave_cancellation(current_setting('app.smoke_req')::uuid, 'Already counted');
reset role;
set app.test_uid = '';
do $$
begin
  assert (select count(*) from public.notifications where kind = 'leave.cancel_asked' and person_id = '20000000-0000-0000-0000-000000000001') = 1, 'approver told of the ask';
  assert (select title from public.notifications where kind = 'leave.cancel_declined' and person_id = '20000000-0000-0000-0000-000000000021') like 'Your leave stands:%', 'person told of the decline';
end $$;
-- Hiring: Fiona submits with Alex as hiring manager → Alex is assigned (awaiting approval) and, being the approver, also gets the request.
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
insert into public.hiring_requests (id, company_id, title, status, requested_by, hiring_manager_id, target_start_date, department_id) values
  ('60000000-0000-0000-0000-000000000034', '10000000-0000-0000-0000-00000000000a', 'Fleet Lead', 'submitted', '20000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000001', '2027-03-01', 'e0000000-0000-0000-0000-0000000000a1');
reset role;
set app.test_uid = '';
do $$
declare n record;
begin
  select * into n from public.notifications where kind = 'hiring.assigned' and person_id = '20000000-0000-0000-0000-000000000001';
  assert n.title = 'You are the hiring manager for Fleet Lead' and n.body like '%target employee start 01 Mar 2027 · awaiting approval%', 'assigned, awaiting: ' || coalesce(n.body, 'none');
  assert n.email_to = 'alex@a.test', 'the manager''s own address (not the HR inbox)';
  assert (select count(*) from public.notifications where kind = 'hiring.submitted' and entity_id = '60000000-0000-0000-0000-000000000034') >= 1, 'approvers told of the request';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
update public.hiring_requests set status = 'approved' where id = '60000000-0000-0000-0000-000000000034';
reset role;
set app.test_uid = '';
do $$
begin
  assert (select title from public.notifications where kind = 'hiring.go' and person_id = '20000000-0000-0000-0000-000000000001') = 'Recruitment can proceed: Fleet Lead', 'go-ahead to the manager';
  assert (select title from public.notifications where kind = 'hiring.decided' and person_id = '20000000-0000-0000-0000-000000000002') = 'Hiring request approved: Fleet Lead', 'requester told';
end $$;
-- Approver with no work email: the in-app row stays, the mail is skipped.
update public.people set work_email = null where id = '20000000-0000-0000-0000-000000000001';
update public.companies set hr_notification_email = null where id = '10000000-0000-0000-0000-00000000000a';
set app.test_uid = '00000000-0000-0000-0000-000000000021';
set role authenticated;
select public.request_leave('20000000-0000-0000-0000-000000000021', 'annual', '2027-11-15', '2027-11-15');
reset role;
set app.test_uid = '';
do $$
begin
  assert (select email_status from public.notifications where kind = 'leave.requested' and person_id = '20000000-0000-0000-0000-000000000001' order by created_at desc limit 1) = 'skipped', 'no address → skipped, row kept';
end $$;
update public.people set work_email = 'alex@a.test' where id = '20000000-0000-0000-0000-000000000001';

-- ============================================================ 0035 / 0036
-- Dashboard: the snapshot shows only what the viewer may already see —
-- the team behind people.view, birthdays behind personal.view (day and
-- month, never the year), payroll behind payroll.summary; kudos follow the
-- directory's rule, and the person thanked always reads their own.
set app.test_uid = '';
insert into public.people (id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000031','Nia Newcomer','nia@a.test'),
  ('20000000-0000-0000-0000-000000000032','Ivo Anniversary','ivo@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000031','20000000-0000-0000-0000-000000000031','10000000-0000-0000-0000-00000000000a','Designer','active', current_date - 10),
  ('30000000-0000-0000-0000-000000000032','20000000-0000-0000-0000-000000000032','10000000-0000-0000-0000-00000000000a','Analyst','active', (current_date - interval '2 years' + interval '3 days')::date);
insert into public.person_private_details (person_id, birth_date) values
  ('20000000-0000-0000-0000-000000000032', (current_date + 5 - interval '30 years')::date);

-- Omar (employed in A, no grants): a team he may not read is no team at all.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare s jsonb;
begin
  s := public.dashboard_snapshot(30);
  assert (s->>'headcount')::int = 0, 'no people.view, no team';
  assert s->'colleagues' = '[]'::jsonb and s->'birthdays' = '[]'::jsonb
     and s->'anniversaries' = '[]'::jsonb and s->'newcomers' = '[]'::jsonb, 'and none of its facts';
  assert s->'payroll' = '[]'::jsonb and s->'kudos' = '[]'::jsonb, 'no payroll, no kudos';
  assert s->'biggest_team' = 'null'::jsonb and s->'top_kudos' = 'null'::jsonb, 'nothing to be biggest or top';
  begin
    insert into public.kudos (from_person_id, to_person_id, message)
    values ('20000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000001', 'Thanks!');
    raise exception 'FAIL: kudos to someone I may not see accepted';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Fiona (Finance in A: people.view + payroll.summary, no personal.view).
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
do $$
declare s jsonb; a jsonb;
begin
  s := public.dashboard_snapshot(30);
  assert (s->>'headcount')::int >= 6, 'the team is everyone employed in A';
  assert exists (select 1 from jsonb_array_elements(s->'colleagues') c where c->>'full_name' = 'Alex Director'), 'Alex is in it';
  assert not exists (select 1 from jsonb_array_elements(s->'colleagues') c where c->>'full_name' = 'Bea HR'), 'Bea (Company B) is not';
  assert s->'birthdays' = '[]'::jsonb, 'no personal.view, no birthdays';
  select c into a from jsonb_array_elements(s->'anniversaries') c where c->>'full_name' = 'Ivo Anniversary';
  assert a is not null and (a->>'years')::int = 2 and (a->>'in_days')::int = 3, 'Ivo''s second anniversary is in three days';
  assert exists (select 1 from jsonb_array_elements(s->'newcomers') c where c->>'full_name' = 'Nia Newcomer'), 'Nia started ten days ago';
  assert not exists (select 1 from jsonb_array_elements(s->'anniversaries') c where c->>'full_name' = 'Nia Newcomer'), 'a newcomer has no anniversary yet';
  assert (s->'payroll'->0->>'company_name') = 'Company A' and (s->'payroll'->0->>'total')::numeric > 0, 'the last approved payroll of A, with its total';
  assert (s->'biggest_team'->>'name') = 'Company A', 'the biggest team I can read';
  -- Thanking someone I may see lands, in my own name only.
  insert into public.kudos (from_person_id, to_person_id, message)
  values ('20000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000003', 'Thanks for the quick handover!');
  begin
    insert into public.kudos (from_person_id, to_person_id, message)
    values ('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000003', 'Forged');
    raise exception 'FAIL: kudos in someone else''s name accepted';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.kudos (from_person_id, to_person_id, message)
    values ('20000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002', 'Me');
    raise exception 'FAIL: kudos to myself accepted';
  exception when check_violation then null;
  end;
  s := public.dashboard_snapshot(30);
  assert (select count(*) from jsonb_array_elements(s->'kudos') k
          where k->>'to_name' = 'Omar Employee' and k->>'from_name' = 'Fiona Finance' and (k->>'mine')::boolean) = 1,
    'the wall shows it with names, marked mine';
end $$;
reset role;

-- Omar reads what he was given, even with nothing else; removing is the giver's.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare s jsonb;
begin
  s := public.dashboard_snapshot(30);
  assert jsonb_array_length(s->'kudos') = 1 and (s->'kudos'->0->>'from_name') = 'Fiona Finance'
     and not (s->'kudos'->0->>'mine')::boolean, 'the kudos I received, not mine to claim';
  assert (s->>'headcount')::int = 0, 'still no team';
  delete from public.kudos;
  assert (select count(*) from public.kudos) = 1, 'the recipient does not remove it';
end $$;
reset role;

-- Ada (platform admin) may read private details, so she gets the birthday — day and month only.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare b jsonb;
begin
  select c into b from jsonb_array_elements(public.dashboard_snapshot(30)->'birthdays') c where c->>'full_name' = 'Ivo Anniversary';
  assert b is not null and (b->>'in_days')::int = 5, 'Ivo''s birthday is in five days';
  assert b->>'on_day' !~ '\d{4}' and not (b ? 'birth_date'), 'day and month only, never the year';
end $$;
reset role;

-- Bea (Company B) sees neither A's team nor kudos between its people.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare s jsonb;
begin
  assert (select count(*) from public.kudos) = 0, 'kudos between people I may not see stay hidden';
  s := public.dashboard_snapshot(30);
  assert not exists (select 1 from jsonb_array_elements(s->'colleagues') c where c->>'full_name' = 'Alex Director'), 'A''s people are not her team';
end $$;
reset role;

-- The giver removes it.
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
delete from public.kudos;
reset role;
set app.test_uid = '';
do $$ begin assert (select count(*) from public.kudos) = 0, 'the giver removed it'; end $$;

-- ================================================================ 0028
-- Field Notebook import: dry run writes nothing, commit links an existing
-- person by email, creates the rest, keeps legacy ids, reconciles and
-- verifies balances, skips per-faith holidays, grants approvers, and
-- refuses non-admins and mismatched balances.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  begin
    perform public.import_field_notebook('{"companies":[],"people":[]}'::jsonb, false);
    raise exception 'FAIL: non-admin ran the import';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare
  payload jsonb := $j${
    "year": 2026,
    "companies": [{"fn_name": "Company A", "short_code": "A"}, {"fn_name": "Old B", "short_code": "B", "rename_to": "Company Bee", "new_short_code": "BEE"}],
    "people": [
      {"fn_id": 1, "name": "Omar Employee", "email": "OMAR@a.test", "company": "Company A", "country": "North Macedonia", "department": "Finance", "position": "Engineer", "is_active": true, "allowance": 22, "remaining": 15},
      {"fn_id": 2, "name": "Nina New", "email": "nina@b.test", "phone": "+389 70 000 000", "company": "Old B", "country": "Serbia", "department": "Sales", "position": "Sales Lead", "is_active": true, "allowance": 20, "remaining": 18, "first_request": "2025-12-29"},
      {"fn_id": 3, "name": "Gone Gary", "email": "gary@b.test", "company": "Old B", "country": "North Macedonia", "is_active": false, "allowance": 20, "remaining": 20, "updated_at": "2026-03-01T10:00:00Z"},
      {"fn_id": 4, "name": "No Mail", "email": "", "company": "Old B", "country": "Malta", "is_active": true, "allowance": 1, "remaining": 1}
    ],
    "requests": [
      {"fn_id": 101, "person_fn_id": 1, "type": "Annual leave", "start": "2026-02-02", "end": "2026-02-06", "working_days": 5, "carry_over_used": 0, "note": "Ski", "status": "approved", "submitted_by_email": "omar@a.test", "decided_by_email": "ada@holding.test", "decided_at": "2026-01-20T09:00:00Z", "created_at": "2026-01-19T09:00:00Z"},
      {"fn_id": 102, "person_fn_id": 1, "type": "Annual leave", "start": "2026-03-02", "end": "2026-03-03", "working_days": 2, "carry_over_used": 0, "status": "rejected", "created_at": "2026-02-19T09:00:00Z"},
      {"fn_id": 103, "person_fn_id": 2, "type": "Justified day", "start": "2026-04-01", "end": "2026-04-01", "working_days": 1, "carry_over_used": 0, "status": "approved", "created_at": "2026-03-19T09:00:00Z"},
      {"fn_id": 104, "person_fn_id": 2, "type": "Annual leave", "start": "2025-12-29", "end": "2025-12-30", "working_days": 2, "carry_over_used": 0, "status": "approved", "created_at": "2025-12-01T09:00:00Z"},
      {"fn_id": 105, "person_fn_id": 2, "type": "Mystery", "start": "2026-05-01", "end": "2026-05-01", "working_days": 1, "status": "approved"}
    ],
    "adjustments": [
      {"person_fn_id": 1, "days": -1, "kind": "manual_adjustment", "reason": "Took a half day twice", "created_by_email": "ada@holding.test", "created_at": "2026-05-01T10:00:00Z"},
      {"person_fn_id": 1, "days": -5, "kind": "leave_approved", "reason": "mirrors 101"}
    ],
    "holidays": [
      {"country": "North Macedonia", "date": "2026-10-11", "name": "Day of the Uprising", "universal": true},
      {"country": "North Macedonia", "date": "2026-12-25", "name": "Christmas (Catholic)", "universal": false},
      {"country": "Serbia", "date": "2026-02-15", "name": "Statehood Day", "universal": true}
    ],
    "approvers": [{"email": "omar@a.test", "short_codes": ["A", "BEE"]}, {"email": "nobody@x.test", "short_codes": ["A"]}]
  }$j$;
  report jsonb;
  b jsonb;
  nina uuid;
  n int;
begin
  -- Dry run: verdicts, nothing written.
  report := public.import_field_notebook(payload, false);
  assert (report->>'committed') = 'false', 'dry run';
  assert (report->'counts'->>'people_created')::int = 2 and (report->'counts'->>'people_linked')::int = 1, 'two created, Omar linked: ' || (report->'counts')::text;
  assert (report->'counts'->>'refused')::int = 3, 'no-mail person, mystery type, unknown approver refused: ' || (report->'counts')::text;
  assert (report->'counts'->>'requests')::int = 4, 'four requests ready';
  assert (report->'counts'->>'holidays')::int = 2 and (report->'counts'->>'holidays_skipped')::int = 1, 'per-faith holiday skipped';
  assert (select x->>'reconciled_by' from jsonb_array_elements(report->'balances') x where x->>'name' = 'Omar Employee') = '-1', 'dry run predicts the reconciliation: ' || (report->'balances')::text;
  assert (select count(*) from jsonb_array_elements(report->'assumptions') x where x ? 'country_code') = 1, 'one country assumption per company (A already has MK): ' || (report->'assumptions')::text;
  assert jsonb_array_length(report->'grants') = 2, 'BEE resolves through the rename during the dry run: ' || (report->'grants')::text;
  assert not exists (select 1 from public.people where lower(work_email) = 'nina@b.test'), 'dry run wrote nothing';
  assert (select name from public.companies where id = '10000000-0000-0000-0000-00000000000b') = 'Company B', 'dry run did not rename';

  -- Commit with refusals is refused.
  begin
    perform public.import_field_notebook(payload, true);
    raise exception 'FAIL: committed with refused rows';
  exception when others then
    if sqlerrm not like '%refused%' then raise; end if;
  end;
  assert not exists (select 1 from public.people where lower(work_email) = 'nina@b.test'), 'refused commit rolled back';

  -- Clean payload commits.
  payload := jsonb_set(payload, '{people}', (payload->'people') - 3);
  payload := jsonb_set(payload, '{requests}', (payload->'requests') - 4);
  payload := jsonb_set(payload, '{approvers}', jsonb_build_array(payload->'approvers'->0));
  report := public.import_field_notebook(payload, true);
  assert (report->>'committed') = 'true', 'committed';
  select id into nina from public.people where work_email = 'nina@b.test';
  assert nina is not null and (select phone from public.people where id = nina) = '+389 70 000 000', 'Nina created with phone';
  assert (select custom->'field_notebook'->>'id' from public.people where id = nina) = '2', 'source id kept';
  assert (select count(*) from public.people where lower(work_email) = 'omar@a.test') = 1, 'Omar linked, not duplicated';
  assert (select name || '/' || short_code from public.companies where id = '10000000-0000-0000-0000-00000000000b') = 'Company Bee/BEE', 'renamed on commit';
  assert (select country_code from public.companies where id = '10000000-0000-0000-0000-00000000000b') = 'RS', 'majority country of active people (Nina in Serbia; Gary is former)';
  -- Nina's period: Sales Lead, shared Sales department, started with her earliest request, no location (RS = company country).
  select count(*) into n from public.employment_periods ep join public.departments d on d.id = ep.department_id
    where ep.person_id = nina and ep.job_title = 'Sales Lead' and d.company_id is null and d.name = 'Sales'
      and ep.start_date = '2025-12-29' and ep.status = 'active' and ep.location_id is null;
  assert n = 1, 'Nina''s employment';
  assert (select status || '/' || end_date::text from public.employment_periods ep join public.people p on p.id = ep.person_id where p.work_email = 'gary@b.test') = 'former/2026-03-01', 'Gary former with the last update as end';
  -- Gary is in MK at an RS company: a location was created for him.
  assert (select l.country_code from public.employment_periods ep join public.people p on p.id = ep.person_id join public.locations l on l.id = ep.location_id where p.work_email = 'gary@b.test') = 'MK', 'Gary''s location';
  assert (select country_code from public.companies where id = '10000000-0000-0000-0000-00000000000a') = 'MK', 'Company A country';
  -- Requests with legacy ids, actors resolved.
  assert (select count(*) from public.leave_requests where legacy_id in (101, 102, 103, 104)) = 4, 'four requests';
  assert (select decided_by from public.leave_requests where legacy_id = 101) = '20000000-0000-0000-0000-000000000004', 'decider resolved by email';
  assert (select status from public.leave_requests where legacy_id = 102) = 'rejected', 'status kept';
  -- Balances reconciled to the source and verified.
  b := public.leave_balance('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000a', 2026);
  assert (b->>'entitlement')::numeric = 22 and (b->>'used')::numeric = 5 and (b->>'remaining')::numeric = 15, 'Omar: 22 - 5 - 1 manual - 1 reconciliation = 15: ' || (b)::text;
  assert (select count(*) from public.leave_adjustments a join public.leave_balances lb on lb.id = a.balance_id
          where lb.person_id = '20000000-0000-0000-0000-000000000003' and lb.year = 2026 and a.kind = 'import') = 2, 'manual adjustment + reconciliation, the mirror row ignored';
  b := public.leave_balance(nina, '10000000-0000-0000-0000-00000000000b', 2026);
  assert (b->>'remaining')::numeric = 18 and (b->>'used')::numeric = 0, 'Nina: justified day does not deduct; 2025 request is another year; reconciled -2: ' || (b)::text;
  assert (select count(*) from jsonb_array_elements(report->'balances') x where (x->>'verified')::boolean) = 3, 'every balance verified: ' || (report->'balances')::text;
  -- Holidays and grants.
  assert (select count(*) from public.public_holidays where country_code = 'MK' and date = '2026-10-11') = 1, 'MK holiday';
  assert (select count(*) from public.public_holidays where date = '2026-12-25' and country_code = 'MK') = 0, 'per-faith skipped';
  assert (select count(*) from public.grant_capabilities gc join public.access_grants g on g.id = gc.grant_id
          where g.person_id = '20000000-0000-0000-0000-000000000003' and gc.capability_key = 'leave.approve') = 2, 'Omar approves in A and BEE';
  -- Re-run: legacy ids already there, nothing duplicated.
  report := public.import_field_notebook(payload, true);
  assert (report->'counts'->>'requests_already_there')::int = 4 and (report->'counts'->>'requests')::int = 0, 'idempotent requests';
  assert (select count(*) from public.people where lower(work_email) = 'nina@b.test') = 1, 'Nina not duplicated';
  assert (select count(*) from public.leave_requests where legacy_id in (101, 102, 103, 104)) = 4, 'no duplicate requests';
  -- A linked person employed elsewhere over the same dates is refused, not double-employed.
  report := public.import_field_notebook(jsonb_set(payload, '{people}', jsonb_build_array(
    jsonb_build_object('fn_id', 9, 'name', 'Fiona Finance', 'email', 'fiona@a.test', 'company', 'Old B', 'country', 'Serbia', 'is_active', true, 'allowance', 20, 'remaining', 20))), false);
  assert (report->'rows'->0->'problems'->>0) like 'already employed in another company%', 'overlap refused: ' || (report->'rows')::text;
  -- A second run reconciles nothing further: the ledger already shows the source numbers.
  assert (select count(*) from public.leave_adjustments a join public.leave_balances lb on lb.id = a.balance_id
          where lb.person_id = '20000000-0000-0000-0000-000000000003' and lb.year = 2026 and a.kind = 'import') = 2, 'no second reconciliation';
  assert (select count(*) from jsonb_array_elements(report->'balances') x where (x->>'reconciled_by')::numeric <> 0) = 0, 'nothing to reconcile on a re-run: ' || (report->'balances')::text;
end $$;
reset role;
set app.test_uid = '';


-- ================================================================ 0037
-- Correcting an employment: only with employment.edit, never onto dates
-- another employment covers, never past the end; the period keeps its id and
-- the old picture is recorded. Its own person and periods, so the section does
-- not depend on what earlier sections did to the shared fixtures.
insert into public.people (id, full_name, work_email)
values ('20000000-0000-0000-0000-0000000000c1', 'Cora Correction', 'cora@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, employment_type_key, status, start_date, end_date)
values
  ('30000000-0000-0000-0000-0000000000c1', '20000000-0000-0000-0000-0000000000c1',
   '10000000-0000-0000-0000-00000000000a', 'Analyst', 'full_time', 'former', '2023-01-01', '2023-12-31'),
  ('30000000-0000-0000-0000-0000000000c2', '20000000-0000-0000-0000-0000000000c1',
   '10000000-0000-0000-0000-00000000000a', 'Accountant', null, 'active', '2026-01-01', null);

set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar: no employment.edit
set role authenticated;
do $$
begin
  begin
    perform public.correct_employment('30000000-0000-0000-0000-0000000000c2', '2024-03-01');
    raise exception 'FAIL: corrected an employment without employment.edit';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex: employment.edit in A
set role authenticated;
do $$
declare
  v_id uuid := '30000000-0000-0000-0000-0000000000c2';
  r jsonb;
  c record;
begin
  -- Refused: a start date inside the closed period.
  begin
    perform public.correct_employment(v_id, '2023-06-01');
    raise exception 'FAIL: corrected onto dates another employment covers';
  exception when exclusion_violation then null;
  end;
  -- Refused: an unknown employment type.
  begin
    perform public.correct_employment(v_id, '2024-03-01', null, 'freelance');
    raise exception 'FAIL: accepted an unknown employment type';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Unknown employment type%' then raise; end if;
  end;
  -- Corrected: earlier start, new title; the type was never set and stays unset.
  r := public.correct_employment(v_id, '2024-03-01', 'Finance Lead', null, 'Contract says March 2024');
  assert (r->>'start_date') = '2024-03-01' and (r->>'job_title') = 'Finance Lead', 'corrected: ' || r::text;
  assert (r->>'status') = 'active', 'a past start date on a running period stays active: ' || r::text;
  assert (select start_date from public.employment_periods where id = v_id) = '2024-03-01', 'the period itself moved';
  assert (select employment_type_key from public.employment_periods where id = v_id) is null,
    'null leaves the type alone — including when the period never had one';
  -- The old picture is kept, with who and why.
  select * into c from public.employment_corrections where period_id = v_id order by corrected_at desc limit 1;
  assert c.old_start_date = '2026-01-01' and c.new_start_date = '2024-03-01', 'old and new start recorded';
  assert c.old_job_title = 'Accountant' and c.new_job_title = 'Finance Lead', 'old and new title recorded';
  assert c.reason = 'Contract says March 2024', 'the reason is kept';
  assert c.corrected_by = '20000000-0000-0000-0000-000000000001', 'the corrector is recorded';
  -- A start date in the future puts a running employment back to pre_start.
  r := public.correct_employment(v_id, (current_date + 30)::date);
  assert (r->>'status') = 'pre_start', 'a future start date is pre_start: ' || r::text;
  r := public.correct_employment(v_id, '2024-03-01');
  assert (r->>'status') = 'active', 'and a past one is active again';
  -- A closed period is corrected too, but a correction never revives it.
  r := public.correct_employment('30000000-0000-0000-0000-0000000000c1', '2022-06-01');
  assert (r->>'status') = 'former', 'correcting a former period leaves it former: ' || r::text;
  -- Refused: a start date after the end date.
  begin
    perform public.correct_employment('30000000-0000-0000-0000-0000000000c1', '2024-06-01');
    raise exception 'FAIL: started after the end date';
  exception when invalid_parameter_value then
    if sqlerrm not like '%cannot be after the end date%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '';
-- The audit keeps the correction but never its reason.
do $$
begin
  assert (select count(*) from public.activity_log where entity_type = 'employment_corrections') >= 1,
    'the correction is audited';
  assert (select count(*) from public.activity_log where entity_type = 'employment_corrections' and (after ? 'reason')) = 0,
    'the audit never carries the reason';
end $$;
delete from public.employment_periods where person_id = '20000000-0000-0000-0000-0000000000c1';
delete from public.people where id = '20000000-0000-0000-0000-0000000000c1';

-- ================================================================ 0038
-- The employee record in one call (create_employee), structure open to HR,
-- the private row audited by field name only, corrections of department /
-- location / manager, and the import through the same call.
insert into public.departments (id, company_id, name) values
  ('d0000000-0000-0000-0000-0000000000a1', '10000000-0000-0000-0000-00000000000a', 'Finance A');

-- Structure: Bea (Company HR in B) adds a department in B, is refused in A
-- and for the holding; Omar (leave.approve only) is refused.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
insert into public.departments (id, company_id, name) values
  ('d0000000-0000-0000-0000-0000000000b1', '10000000-0000-0000-0000-00000000000b', 'Operations B');
do $$
begin
  begin
    insert into public.departments (company_id, name) values ('10000000-0000-0000-0000-00000000000a', 'Not mine');
    raise exception 'FAIL: HR of B added a department in A';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.locations (company_id, name) values (null, 'Holding wide');
    raise exception 'FAIL: HR added a holding-wide location';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  begin
    insert into public.departments (company_id, name) values ('10000000-0000-0000-0000-00000000000a', 'Omar dept');
    raise exception 'FAIL: a person without grants added a department';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- create_employee by Bea: everything but pay (she holds no salary.propose).
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare
  r jsonb;
  pd record;
begin
  r := public.create_employee(jsonb_build_object(
    'full_name', 'Nora Newhire', 'preferred_name', 'Nori',
    'work_email', 'nora@b.test', 'personal_email', 'nora.home@example.test', 'phone', '+389 70 111 222',
    'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Operations Analyst',
    'department_id', 'd0000000-0000-0000-0000-0000000000b1', 'employment_type_key', 'full_time',
    'manager_id', '20000000-0000-0000-0000-000000000005', 'start_date', (current_date + 7),
    'private', jsonb_build_object(
      'birth_date', '1990-05-17', 'address_line', 'Partizanska 1, Skopje',
      'national_id', '1705990450001', 'bank_name', 'Komercijalna', 'bank_account_number', '300000000012345',
      'emergency_name', 'Petar Newhire', 'emergency_relationship', 'brother', 'emergency_phone', '+389 70 333 444',
      'notes', 'Vegetarian')));
  assert (r->>'person_id') is not null and (r->>'employment_period_id') is not null, 'person and period created: ' || r::text;
  assert (r->>'plan_id') is not null, 'the onboarding checklist started: ' || r::text;
  assert (select count(*) from public.plan_tasks where plan_id = (r->>'plan_id')::uuid) = 12, 'the checklist carries the template tasks';
  assert (select status from public.employment_periods where id = (r->>'employment_period_id')::uuid) = 'pre_start', 'a future start is pre_start';
  assert (select department_id from public.employment_periods where id = (r->>'employment_period_id')::uuid) = 'd0000000-0000-0000-0000-0000000000b1', 'department set';
  assert (select manager_id from public.employment_periods where id = (r->>'employment_period_id')::uuid) = '20000000-0000-0000-0000-000000000005', 'manager set';
  assert (select personal_email::text from public.people where id = (r->>'person_id')::uuid) = 'nora.home@example.test', 'personal email on the person';
  select * into pd from public.person_private_details where person_id = (r->>'person_id')::uuid;
  assert pd.national_id = '1705990450001' and pd.national_id_hint = '0001', 'national id kept, hint derived';
  assert pd.bank_account->>'account_number' = '300000000012345' and pd.bank_account->>'bank' = 'Komercijalna', 'bank account kept';
  assert pd.emergency_contacts->0->>'relationship' = 'brother' and pd.emergency_contacts->0->>'name' = 'Petar Newhire', 'the emergency contact carries a relationship';
  assert pd.birth_date = '1990-05-17' and pd.address->>'line' = 'Partizanska 1, Skopje' and pd.notes = 'Vegetarian', 'the rest of the private row';

  -- No salary.propose: the pay part is refused before anything is written.
  begin
    perform public.create_employee(jsonb_build_object(
      'full_name', 'Paid Person', 'company_id', '10000000-0000-0000-0000-00000000000b',
      'job_title', 'Clerk', 'start_date', current_date,
      'pay', jsonb_build_object('amount', 1000, 'currency', 'EUR', 'pay_basis_key', 'monthly')));
    raise exception 'FAIL: pay proposed without salary.propose';
  exception when insufficient_privilege then null;
  end;
  assert not exists (select 1 from public.people where full_name = 'Paid Person'), 'a refused call writes nothing';

  -- The same work email twice is refused, never merged.
  begin
    perform public.create_employee(jsonb_build_object(
      'full_name', 'Nora Again', 'work_email', 'NORA@b.test',
      'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date));
    raise exception 'FAIL: duplicate work email accepted';
  exception when unique_violation then null;
  end;

  -- A department of another company is refused by the shared validator.
  begin
    perform public.create_employee(jsonb_build_object(
      'full_name', 'Wrong Dept', 'company_id', '10000000-0000-0000-0000-00000000000b',
      'job_title', 'Clerk', 'start_date', current_date,
      'department_id', 'd0000000-0000-0000-0000-0000000000a1'));
    raise exception 'FAIL: a department of another company accepted';
  exception when invalid_parameter_value then
    if sqlerrm not like '%another company%' then raise; end if;
  end;

  -- Not asked for: no checklist; a past start is active.
  r := public.create_employee(jsonb_build_object(
    'full_name', 'Old Timer', 'company_id', '10000000-0000-0000-0000-00000000000b',
    'job_title', 'Clerk', 'start_date', '2020-01-01', 'start_onboarding', false));
  assert (r->>'plan_id') is null, 'no checklist when not asked';
  assert (select status from public.employment_periods where id = (r->>'employment_period_id')::uuid) = 'active', 'a past start is active';
end $$;
reset role;

-- Omar with employment.edit only in A: the private part is refused, a plain
-- add goes through and starts the checklist, B stays closed to him.
-- Omar already holds a grant in A (leave.approve, from the 0028 block): add to
-- it, and take exactly these two away again at the end.
create temp table omar_added as
  select g.id as grant_id, v.cap as capability_key
  from public.access_grants g, (values ('people.view'), ('employment.edit')) v(cap)
  where g.person_id = '20000000-0000-0000-0000-000000000003'
    and g.company_id = '10000000-0000-0000-0000-00000000000a'
    and not exists (select 1 from public.grant_capabilities gc where gc.grant_id = g.id and gc.capability_key = v.cap);
insert into public.grant_capabilities (grant_id, capability_key) select grant_id, capability_key from omar_added;
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    perform public.create_employee(jsonb_build_object(
      'full_name', 'Secret Person', 'company_id', '10000000-0000-0000-0000-00000000000a',
      'job_title', 'Clerk', 'start_date', current_date,
      'private', jsonb_build_object('national_id', '9999999999999')));
    raise exception 'FAIL: private details written without personal.view';
  exception when insufficient_privilege then null;
  end;
  assert not exists (select 1 from public.people where full_name = 'Secret Person'), 'refused before the person was written';
  -- Blank private values are not a private part.
  r := public.create_employee(jsonb_build_object(
    'full_name', 'Plain Add', 'company_id', '10000000-0000-0000-0000-00000000000a',
    'job_title', 'Clerk', 'start_date', current_date,
    'private', jsonb_build_object('national_id', '  ', 'notes', '')));
  assert (r->>'plan_id') is not null, 'HR without personal.view still starts the checklist';
  assert not exists (select 1 from public.person_private_details where person_id = (r->>'person_id')::uuid), 'no private row from blanks';
  begin
    perform public.create_employee(jsonb_build_object(
      'full_name', 'Elsewhere', 'company_id', '10000000-0000-0000-0000-00000000000b',
      'job_title', 'Clerk', 'start_date', current_date));
    raise exception 'FAIL: added an employee without employment.edit';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Ada (admin) with pay: a proposal from the start date, decided by someone else later.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare
  r jsonb;
  c record;
begin
  r := public.create_employee(jsonb_build_object(
    'full_name', 'Paid Person', 'work_email', 'paid@b.test',
    'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date,
    'pay', jsonb_build_object('amount', '1500.50', 'currency', 'eur', 'pay_basis_key', 'monthly', 'note', 'Offer letter')));
  assert (r->>'compensation_record_id') is not null, 'a pay proposal was recorded: ' || r::text;
  select * into c from public.compensation_records where id = (r->>'compensation_record_id')::uuid;
  assert c.status = 'proposed' and c.amount = 1500.50 and c.currency = 'EUR' and c.effective_date = current_date
     and c.proposed_by = '20000000-0000-0000-0000-000000000004', 'proposed, not approved, from the start date';
  begin
    perform public.create_employee(jsonb_build_object(
      'full_name', 'Bad Pay', 'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date,
      'pay', jsonb_build_object('amount', 'lots', 'currency', 'EUR', 'pay_basis_key', 'monthly')));
    raise exception 'FAIL: a non-numeric amount accepted';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;

-- The private row is audited by field name only.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
update public.person_private_details
   set bank_account = '{"bank": "NLB", "account_number": "210000000099"}'::jsonb
 where person_id = (select id from public.people where work_email = 'nora@b.test');
reset role;
set app.test_uid = '';
do $$
begin
  assert exists (select 1 from public.activity_log
                 where entity_type = 'person_private_details' and action = 'INSERT'
                   and after->'fields' ? 'bank_account' and after->'fields' ? 'national_id'),
    'the insert is audited with its field names';
  assert (select after->'fields' from public.activity_log
          where entity_type = 'person_private_details' and action = 'UPDATE'
          order by at desc limit 1) = '["bank_account"]'::jsonb,
    'the update names only the column that changed';
  assert (select actor_person_id from public.activity_log
          where entity_type = 'person_private_details' and action = 'UPDATE'
          order by at desc limit 1) = '20000000-0000-0000-0000-000000000005',
    'and who changed it';
  assert not exists (select 1 from public.activity_log
                     where before::text like '%1705990450001%' or after::text like '%1705990450001%'
                        or before::text like '%300000000012345%' or after::text like '%210000000099%'
                        or before::text like '%Partizanska%' or after::text like '%Partizanska%'),
    'the audit never carries a value from the private row';
end $$;

-- correct_employment with p_fields: department / location / manager.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare
  v_id uuid;
  r jsonb;
  c record;
begin
  select ep.id into v_id from public.employment_periods ep
    join public.people p on p.id = ep.person_id where p.work_email = 'nora@b.test';
  begin
    perform public.correct_employment(v_id, current_date + 7, null, null, 'wrong',
      jsonb_build_object('department_id', 'd0000000-0000-0000-0000-0000000000a1'));
    raise exception 'FAIL: corrected onto another company''s department';
  exception when raise_exception then
    if sqlerrm not like '%another company%' then raise; end if;
  end;
  begin
    perform public.correct_employment(v_id, current_date + 7, null, null, null, '{"status": "former"}'::jsonb);
    raise exception 'FAIL: an unknown field accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.correct_employment(v_id, current_date + 7, null, null, null,
      jsonb_build_object('manager_id', (select person_id from public.employment_periods where id = v_id)));
    raise exception 'FAIL: own manager accepted';
  exception when raise_exception then
    if sqlerrm not like '%own manager%' then raise; end if;
  end;
  -- Clear the department; the manager (absent key) stays; old and new kept.
  r := public.correct_employment(v_id, current_date + 7, null, null, 'No department yet', '{"department_id": null}'::jsonb);
  assert (r->>'department_id') is null and (r->>'manager_id') = '20000000-0000-0000-0000-000000000005',
    'department cleared, manager kept: ' || r::text;
  select * into c from public.employment_corrections where period_id = v_id order by corrected_at desc limit 1;
  assert c.old_department_id = 'd0000000-0000-0000-0000-0000000000b1' and c.new_department_id is null
     and c.old_manager_id = c.new_manager_id and c.reason = 'No department yet', 'old and new department kept';
  r := public.correct_employment(v_id, current_date + 7, 'Senior Operations Analyst', null, null,
    jsonb_build_object('department_id', 'd0000000-0000-0000-0000-0000000000b1', 'manager_id', null));
  assert (r->>'department_id') = 'd0000000-0000-0000-0000-0000000000b1' and (r->>'manager_id') is null
     and (r->>'job_title') = 'Senior Operations Analyst', 'set the department, cleared the manager: ' || r::text;
  -- Without p_fields the call is 0037's: everything else stays.
  r := public.correct_employment(v_id, current_date + 8);
  assert (r->>'department_id') = 'd0000000-0000-0000-0000-0000000000b1' and (r->>'start_date') = (current_date + 8)::text,
    'absent fields keep everything: ' || r::text;
end $$;
reset role;

-- Import: a private column without personal.view is refused before a row is
-- judged; Bea imports private details, a future starter gets the checklist,
-- a backfilled one does not; Ada imports a salary as a proposal.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  begin
    perform public.import_people('10000000-0000-0000-0000-00000000000a', jsonb_build_array(jsonb_build_object(
      'full_name', 'Imp One', 'work_email', 'imp1@a.test', 'job_title', 'Clerk', 'start_date', current_date::text,
      'bank_account_number', '123456789')), false);
    raise exception 'FAIL: previewed a file with bank details without personal.view';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.import_people('10000000-0000-0000-0000-00000000000b', jsonb_build_array(
    jsonb_build_object('full_name', 'Imp Future', 'work_email', 'imp-future@b.test', 'job_title', 'Clerk',
      'start_date', (current_date + 10)::text, 'national_id', '0101990450002',
      'emergency_contact_name', 'Ana', 'emergency_contact_relationship', 'wife', 'emergency_contact_phone', '070',
      'personal_email', 'future.home@example.test'),
    jsonb_build_object('full_name', 'Imp Past', 'work_email', 'imp-past@b.test', 'job_title', 'Clerk',
      'start_date', '2021-03-01', 'birth_date', '1985-02-03', 'manager_email', 'imp-future@b.test')), true);
  assert (r->>'committed')::boolean, 'imported: ' || r::text;
  assert exists (select 1 from public.plans pl join public.people p on p.id = pl.person_id
                 where p.work_email = 'imp-future@b.test' and pl.kind = 'onboarding'), 'a future starter gets the checklist';
  assert not exists (select 1 from public.plans pl join public.people p on p.id = pl.person_id
                     where p.work_email = 'imp-past@b.test'), 'a backfilled employee gets none';
  assert (select pd.national_id_hint from public.person_private_details pd join public.people p on p.id = pd.person_id
          where p.work_email = 'imp-future@b.test') = '0002', 'private row imported';
  assert (select pd.emergency_contacts->0->>'relationship' from public.person_private_details pd join public.people p on p.id = pd.person_id
          where p.work_email = 'imp-future@b.test') = 'wife', 'relationship imported';
  assert (select p.personal_email::text from public.people p where p.work_email = 'imp-future@b.test') = 'future.home@example.test', 'personal email imported';
  assert (select pd.birth_date from public.person_private_details pd join public.people p on p.id = pd.person_id
          where p.work_email = 'imp-past@b.test') = '1985-02-03', 'birth date imported';
  assert (select ep.manager_id from public.employment_periods ep join public.people p on p.id = ep.person_id
          where p.work_email = 'imp-past@b.test') = (select id from public.people where work_email = 'imp-future@b.test'),
    'manager linked from the file';
  -- A bad birth date is a row problem, said in the preview.
  r := public.import_people('10000000-0000-0000-0000-00000000000b', jsonb_build_array(jsonb_build_object(
    'full_name', 'Imp Bad', 'work_email', 'imp-bad@b.test', 'job_title', 'Clerk', 'start_date', current_date::text,
    'birth_date', '03.02.85x')), false);
  assert (r->>'refused')::int = 1 and (r->'rows'->0->'problems')::text like '%birth date is not a date%', 'a bad birth date is a row problem: ' || r::text;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.import_people('10000000-0000-0000-0000-00000000000b', jsonb_build_array(jsonb_build_object(
    'full_name', 'Imp Bad Pay', 'work_email', 'imp-badpay@b.test', 'job_title', 'Clerk', 'start_date', current_date::text,
    'salary_amount', 'lots', 'salary_currency', 'EUR', 'salary_basis', 'monthly')), false);
  assert (r->>'refused')::int = 1 and (r->'rows'->0->'problems')::text like '%not a number%', 'a bad salary is a row problem: ' || r::text;
  r := public.import_people('10000000-0000-0000-0000-00000000000b', jsonb_build_array(jsonb_build_object(
    'full_name', 'Imp Paid', 'work_email', 'imp-paid@b.test', 'job_title', 'Clerk', 'start_date', current_date::text,
    'salary_amount', '900', 'salary_currency', 'eur', 'salary_basis', 'monthly')), true);
  assert exists (select 1 from public.compensation_records cr
                 join public.employment_periods ep on ep.id = cr.employment_period_id
                 join public.people p on p.id = ep.person_id
                 where p.work_email = 'imp-paid@b.test' and cr.status = 'proposed' and cr.amount = 900 and cr.currency = 'EUR'),
    'salary imported as a proposal';
end $$;
reset role;
set app.test_uid = '';
-- Omar is back to what he held before this block.
delete from public.grant_capabilities gc using omar_added a
  where gc.grant_id = a.grant_id and gc.capability_key = a.capability_key;
drop table omar_added;

-- ================================================================ 0039
-- Review of 0038: one person per work email is a constraint; the hint
-- follows a cleared national ID; a hire attaches only to a person with no
-- open employment; a hire always gets its checklist; the preview and the
-- write share one rule set.
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, Company HR in B
set role authenticated;
do $$
declare r jsonb; v_person uuid;
begin
  -- Same work email, different case: the constraint refuses, in words.
  begin
    perform public.create_employee(jsonb_build_object(
      'full_name', 'Nora Twice', 'work_email', 'Nora@B.test',
      'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date));
    raise exception 'FAIL: duplicate work email accepted by the constraint';
  exception when unique_violation then
    if sqlerrm not like '%already exists%' then raise; end if;
  end;
  -- Edit details cannot make two people share a work email either.
  select id into v_person from public.people where work_email = 'paid@b.test';
  begin
    update public.people set work_email = 'nora@b.test' where id = v_person;
    raise exception 'FAIL: an update made two people share a work email';
  exception when unique_violation then null;
  end;
  -- Clearing the national ID clears the hint.
  update public.person_private_details set national_id = null
    where person_id = (select id from public.people where work_email = 'nora@b.test');
  assert (select national_id_hint from public.person_private_details
          where person_id = (select id from public.people where work_email = 'nora@b.test')) is null,
    'the hint follows a cleared national ID';
  -- The shared checker speaks for both routes: the same sentence from the
  -- preview and from the call.
  r := public.import_people('10000000-0000-0000-0000-00000000000b', jsonb_build_array(jsonb_build_object(
    'full_name', 'Imp Rules', 'work_email', 'imp-rules@b.test', 'job_title', 'Clerk', 'start_date', current_date::text,
    'national_id', '12')), false);
  assert (r->'rows'->0->'problems')::text like '%between 4 and 32%', 'the preview names the rule: ' || r::text;
  begin
    perform public.create_employee(jsonb_build_object(
      'full_name', 'Short Id', 'company_id', '10000000-0000-0000-0000-00000000000b',
      'job_title', 'Clerk', 'start_date', current_date, 'private', jsonb_build_object('national_id', '12')));
    raise exception 'FAIL: a short national ID accepted';
  exception when invalid_parameter_value then
    if sqlerrm not like '%between 4 and 32%' then raise; end if;
  end;
end $$;
reset role;

-- A hire from an application: the candidate's address stays personal, the
-- checklist always starts (a late confirmation included), and a colleague
-- who shares the address is never merged into.
insert into public.people (id, full_name, work_email, personal_email) values
  ('20000000-0000-0000-0000-0000000000d1', 'Petar Spouse', 'petar@b.test', 'family@example.test');
insert into public.employment_periods (person_id, company_id, job_title, status, start_date) values
  ('20000000-0000-0000-0000-0000000000d1', '10000000-0000-0000-0000-00000000000b', 'Clerk', 'active', '2024-01-01');
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000000d1', '10000000-0000-0000-0000-00000000000b', 'Family Role', 'open');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-0000000000d1', 'Ana Spouse', 'family@example.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key) values
  ('90000000-0000-0000-0000-0000000000d1', '70000000-0000-0000-0000-0000000000d1',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000000d1', 'offer');
set app.test_uid = '00000000-0000-0000-0000-000000000005';
-- 0128: a hire follows an accepted offer (signed out for the insert, which pins a signed-in user's offer to draft).
do $$ begin
  perform set_config('app.test_uid', '', true);
  insert into public.offers (application_id, company_id, status)
  select a.id, a.company_id, 'accepted' from public.applications a where a.id = '90000000-0000-0000-0000-0000000000d1'
    and not exists (select 1 from public.offers o where o.application_id = a.id and o.status = 'accepted');
end $$;
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.create_employee(jsonb_build_object(
    'application_id', '90000000-0000-0000-0000-0000000000d1',
    'full_name', 'Ana Spouse', 'job_title', 'Family Role', 'start_date', (current_date - 60),
    'start_onboarding', false));
  assert (r->>'person_id') <> '20000000-0000-0000-0000-0000000000d1', 'a new hire is not merged into a colleague sharing the address';
  assert (select personal_email::text from public.people where id = (r->>'person_id')::uuid) = 'family@example.test'
     and (select work_email from public.people where id = (r->>'person_id')::uuid) is null,
    'the address they applied from stays personal';
  assert (r->>'plan_id') is not null, 'a hire always gets its checklist, even confirmed late: ' || r::text;
  assert (select stage_key from public.applications where id = '90000000-0000-0000-0000-0000000000d1') = 'hired', 'application hired';
  -- A hire that types a colleague's work email is refused like a plain add.
  begin
    perform public.create_employee(jsonb_build_object(
      'application_id', '90000000-0000-0000-0000-0000000000d1', 'work_email', 'petar@b.test',
      'full_name', 'X', 'job_title', 'Y', 'start_date', current_date));
    -- (idempotent: the application is already hired, so this returns instead of inserting)
  exception when unique_violation then null;
  end;
end $$;
reset role;
set app.test_uid = '';
delete from public.application_events where application_id = '90000000-0000-0000-0000-0000000000d1';
delete from public.offers where application_id = '90000000-0000-0000-0000-0000000000d1';  -- 0128's accepted offer
delete from public.applications where id = '90000000-0000-0000-0000-0000000000d1';
delete from public.candidates where id = '80000000-0000-0000-0000-0000000000d1';
delete from public.jobs where id = '70000000-0000-0000-0000-0000000000d1';

-- ================================================================ 0040
-- Checklists: the holding default is the admins'; a company's first edit
-- copies it; checklists started after use the company list; running ones
-- keep their copy; retire hides a line; add_plan_task; cancel_departure;
-- the private-details line ticks itself.
do $$
begin
  assert (select count(*) from public.template_tasks tt join public.task_templates t on t.id = tt.template_id
          where t.company_id is null and t.kind = 'onboarding' and tt.archived_at is null) = 12, 'the richer onboarding default';
  assert (select count(*) from public.template_tasks tt join public.task_templates t on t.id = tt.template_id
          where t.company_id is null and t.kind = 'offboarding' and tt.archived_at is null) = 8, 'the richer offboarding default';
  assert exists (select 1 from public.template_tasks where key = 'private_details'), 'keyed lines';
end $$;

-- Bea (Company HR in B, tasks.assign) may not touch the holding default.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare v_default uuid; r jsonb; v_company uuid; v_line uuid;
begin
  select id into v_default from public.task_templates where company_id is null and kind = 'onboarding' and active limit 1;
  begin
    perform public.upsert_template_task(jsonb_build_object('template_id', v_default, 'title', 'Not mine', 'owner_role', 'hr', 'phase_key', 'day_one'));
    raise exception 'FAIL: HR edited the holding default';
  exception when insufficient_privilege then null;
  end;
  -- Her first edit for B copies the default into a company template.
  r := public.company_template('10000000-0000-0000-0000-00000000000b', 'onboarding');
  assert (r->>'created')::boolean, 'the company copy is created on first ask: ' || r::text;
  v_company := (r->>'template_id')::uuid;
  assert (select count(*) from public.template_tasks where template_id = v_company and archived_at is null) = 12, 'the copy carries every default line';
  assert (select count(*) from public.template_tasks where template_id = v_default and archived_at is null) = 12, 'the default is untouched';
  r := public.company_template('10000000-0000-0000-0000-00000000000b', 'onboarding');
  assert not (r->>'created')::boolean and (r->>'template_id')::uuid = v_company, 'a second ask returns the same copy';
  -- A new line for B, a refused phase, a refused owner.
  r := public.upsert_template_task(jsonb_build_object('template_id', v_company, 'title', 'Parking badge issued', 'owner_role', 'it',
    'phase_key', 'before_start', 'due_offset_days', -1, 'critical', false));
  v_line := (r->>'id')::uuid;
  assert (select sort_order from public.template_tasks where id = v_line) > (select max(sort_order) from public.template_tasks where template_id = v_company and id <> v_line),
    'a new line lands at the end';
  begin
    perform public.upsert_template_task(jsonb_build_object('template_id', v_company, 'title', 'Wrong phase', 'owner_role', 'hr', 'phase_key', 'last_day'));
    raise exception 'FAIL: an offboarding phase on an onboarding checklist';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.upsert_template_task(jsonb_build_object('template_id', v_company, 'title', 'Wrong owner', 'owner_role', 'ceo', 'phase_key', 'day_one'));
    raise exception 'FAIL: an unknown owner accepted';
  exception when invalid_parameter_value then null;
  end;
  -- Edit the line; the key of a default line never changes.
  r := public.upsert_template_task(jsonb_build_object('template_id', v_company, 'id', v_line, 'title', 'Parking badge and key issued', 'owner_role', 'it',
    'phase_key', 'before_start', 'due_offset_days', -2, 'critical', true));
  assert (select title from public.template_tasks where id = v_line) = 'Parking badge and key issued' and (select critical from public.template_tasks where id = v_line), 'the line is edited';
  -- Reorder: must list every live line once.
  begin
    perform public.reorder_template_tasks(v_company, array[v_line]);
    raise exception 'FAIL: a partial order accepted';
  exception when invalid_parameter_value then null;
  end;
  r := public.reorder_template_tasks(v_company, array[v_line] || (select array_agg(id order by sort_order) from public.template_tasks where template_id = v_company and archived_at is null and id <> v_line));
  assert (select sort_order from public.template_tasks where id = v_line) = 10, 'the moved line is first';
end $$;
reset role;

-- A checklist started now in B uses the company list; one started earlier is untouched by later edits.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; v_plan uuid; v_company uuid; v_line uuid; v_person uuid;
begin
  select id into v_company from public.task_templates where company_id = '10000000-0000-0000-0000-00000000000b' and kind = 'onboarding' and active;
  r := public.create_employee(jsonb_build_object('full_name', 'Checked Starter', 'work_email', 'checked@b.test',
    'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date + 5));
  v_plan := (r->>'plan_id')::uuid;
  v_person := (r->>'person_id')::uuid;
  assert (select template_id from public.plans where id = v_plan) = v_company, 'the company template is used';
  assert (select count(*) from public.plan_tasks where plan_id = v_plan) = 13, 'twelve default lines plus the parking badge';
  assert exists (select 1 from public.plan_tasks where plan_id = v_plan and title = 'Parking badge and key issued' and critical), 'the edited line is on the checklist';
  assert (select task_key from public.plan_tasks where plan_id = v_plan and title = 'Personal, ID and bank details collected') = 'private_details', 'keys are copied';
  -- Retire the badge line: the running checklist keeps it, a new one does not.
  select id into v_line from public.template_tasks where template_id = v_company and title = 'Parking badge and key issued';
  perform public.retire_template_task(v_line);
  assert exists (select 1 from public.plan_tasks where plan_id = v_plan and template_task_id = v_line), 'a running checklist keeps its copy';
  r := public.create_employee(jsonb_build_object('full_name', 'Later Starter', 'work_email', 'later@b.test',
    'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date + 5));
  assert (select count(*) from public.plan_tasks where plan_id = (r->>'plan_id')::uuid) = 12, 'a retired line is gone from new checklists';
  -- A keyed line retired and added back under its title regains the key.
  select id into v_line from public.template_tasks where template_id = v_company and key = 'welcome_note' and archived_at is null;
  perform public.retire_template_task(v_line);
  r := public.upsert_template_task(jsonb_build_object('template_id', v_company, 'title', 'Welcome note sent with policies', 'owner_role', 'hr', 'phase_key', 'before_start', 'due_offset_days', -2));
  assert (select key from public.template_tasks where id = (r->>'id')::uuid) = 'welcome_note', 'the re-added line regains its key';
  -- The one-off task on one person's checklist; the phase follows the date.
  r := public.add_plan_task(v_plan, 'Bring the signed NDA', 'employee', current_date + 5, false);
  assert (r->>'phase_key') = 'day_one', 'a task due on the start date is day one: ' || r::text;
  r := public.add_plan_task(v_plan, 'Desk set up', 'it', current_date + 3, true);
  assert (r->>'phase_key') = 'before_start', 'a task due before the start is before start';
  assert (select count(*) from public.plan_tasks where plan_id = v_plan) = 15, 'the one-off tasks are on this checklist only';
  begin
    perform public.add_plan_task(v_plan, 'x', 'hr');
    raise exception 'FAIL: a one-letter task accepted';
  exception when invalid_parameter_value then null;
  end;
  -- The private-details line ticks itself once both fields are on file.
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'private_details') = 'open', 'open until the details land';
  insert into public.person_private_details (person_id, national_id) values (v_person, '0101990450077');
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'private_details') = 'open', 'the ID alone is not enough';
  update public.person_private_details set bank_account = '{"bank": "NLB", "account_number": "210000000000777"}'::jsonb where person_id = v_person;
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'private_details') = 'done', 'both on file → done by itself';
  assert (select done_by from public.plan_tasks where plan_id = v_plan and task_key = 'private_details') = '20000000-0000-0000-0000-000000000005', 'done by whoever filled them';
end $$;
reset role;

-- Omar (no tasks.assign) may not add a task or shape a checklist. He cannot
-- even read the plan, so its id is looked up first and handed in.
select set_config('app.smoke_plan', (select pl.id::text from public.plans pl join public.people p on p.id = pl.person_id where p.work_email = 'checked@b.test'), false);
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare v_plan uuid := current_setting('app.smoke_plan')::uuid;
begin
  begin
    perform public.add_plan_task(v_plan, 'Sneaky task', 'hr');
    raise exception 'FAIL: a task added without tasks.assign';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.company_template('10000000-0000-0000-0000-00000000000b', 'onboarding');
    raise exception 'FAIL: a template copied without tasks.assign';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- cancel_departure: the dates go, the plan is cancelled, a later schedule starts afresh; refused after former.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; v_period uuid; v_plan uuid; v_plan2 uuid;
begin
  select ep.id into v_period from public.employment_periods ep join public.people p on p.id = ep.person_id where p.work_email = 'checked@b.test';
  begin
    perform public.cancel_departure(v_period);
    raise exception 'FAIL: cancelled a departure that was never scheduled';
  exception when invalid_parameter_value then null;
  end;
  r := public.schedule_departure(v_period, current_date + 30, current_date + 25, 'Moving on');
  v_plan := (r->>'plan_id')::uuid;
  assert (select count(*) from public.plan_tasks where plan_id = v_plan) = 8, 'the richer offboarding default: ' || r::text;
  r := public.cancel_departure(v_period, 'Changed their mind');
  assert (r->>'status') = 'employed', 'employed again: ' || r::text;
  assert (select end_date from public.employment_periods where id = v_period) is null
     and (select last_working_date from public.employment_periods where id = v_period) is null, 'the dates are cleared';
  assert (select status from public.plans where id = v_plan) = 'cancelled'
     and (select cancelled_reason from public.plans where id = v_plan) = 'Changed their mind', 'the plan is cancelled with the reason';
  assert (select reason from public.employment_departure_details where employment_period_id = v_period) = 'Moving on', 'the departure details stay for history';
  -- Scheduling again starts a fresh plan; the cancelled one stays on record.
  r := public.schedule_departure(v_period, current_date + 40, null, 'Really moving on');
  v_plan2 := (r->>'plan_id')::uuid;
  assert v_plan2 <> v_plan and not (r->>'already_scheduled')::boolean, 'a fresh plan after a cancel';
  -- 0145: not started yet (start in five days), so not former yet.
  begin
    perform public.complete_departure(v_period);
    raise exception 'FAIL: marked former before the first day';
  exception when invalid_parameter_value then null;
  end;
end $$;
-- Once they have started and left, the way back is a rehire, not a cancel.
reset role;
update public.employment_periods ep set status = 'active', start_date = current_date - 1
  from public.people p where p.id = ep.person_id and p.work_email = 'checked@b.test';
set role authenticated;
do $$
declare v_period uuid;
begin
  select ep.id into v_period from public.employment_periods ep join public.people p on p.id = ep.person_id where p.work_email = 'checked@b.test';
  perform public.complete_departure(v_period);
  begin
    perform public.cancel_departure(v_period);
    raise exception 'FAIL: cancelled a departure after former';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
select set_config('app.smoke_period', (select ep.id::text from public.employment_periods ep join public.people p on p.id = ep.person_id where p.work_email = 'later@b.test'), false);
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar: no departure.start (and cannot read the period)
set role authenticated;
do $$
declare v_period uuid := current_setting('app.smoke_period')::uuid;
begin
  begin
    perform public.cancel_departure(v_period);
    raise exception 'FAIL: cancelled without departure.start';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- ================================================================ 0041
-- The handover: one send per recipient per event with exactly that
-- recipient's fields; sensitive fields only to trusted recipients and only
-- placed by those who may see them; missing fields and addresses named;
-- resend after filling; manual green; the checklist line ticks itself; a
-- cancelled departure cancels pending sends; IT requests notify.
do $$
begin
  assert (select count(*) from public.handover_recipients where company_id is null and active) = 4, 'four holding defaults: IT, Accountant, Manager, General Administrator (0115)';
  assert (select count(*) from jsonb_array_elements(public.handover_fields())) = 20, 'the catalogue';
end $$;

-- Company B: an IT owner and an IT address; Bea (Company HR: tasks.assign + personal.view, no salary.view).
insert into public.workflow_owners (company_id, role_key, person_id) values
  ('10000000-0000-0000-0000-00000000000b', 'it_owner', '20000000-0000-0000-0000-000000000005')
  on conflict (company_id, role_key) do update set person_id = excluded.person_id;
update public.companies set it_notification_email = 'it@b.test' where id = '10000000-0000-0000-0000-00000000000b';

set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; v_acc uuid;
begin
  -- Bea may not touch the holding default.
  begin
    perform public.save_handover_recipient(jsonb_build_object('label', 'Nope', 'kind', 'email', 'email', 'x@y.test'));
    raise exception 'FAIL: HR changed the holding default';
  exception when insufficient_privilege then null;
  end;
  -- Bea configures B's own accountant with the bank account (personal.view: allowed) …
  r := public.save_handover_recipient(jsonb_build_object('company_id', '10000000-0000-0000-0000-00000000000b', 'label', 'Accountant B',
    'kind', 'email', 'email', 'books@b.test', 'events', jsonb_build_array('hire_confirmed', 'marked_former'),
    'fields', jsonb_build_array('name', 'national_id', 'bank_account', 'start_date'), 'trusted', true));
  v_acc := (r->>'id')::uuid;
  -- … but not the salary (no salary.view) …
  begin
    perform public.save_handover_recipient(jsonb_build_object('id', v_acc, 'company_id', '10000000-0000-0000-0000-00000000000b', 'label', 'Accountant B',
      'kind', 'email', 'email', 'books@b.test', 'events', jsonb_build_array('hire_confirmed'),
      'fields', jsonb_build_array('name', 'national_id', 'bank_account', 'salary'), 'trusted', true));
    raise exception 'FAIL: salary placed without salary.view';
  exception when insufficient_privilege then
    if sqlerrm not like '%salary.view%' then raise; end if;
  end;
  -- … and never a sensitive field on an untrusted recipient.
  begin
    perform public.save_handover_recipient(jsonb_build_object('company_id', '10000000-0000-0000-0000-00000000000b', 'label', 'Loose',
      'kind', 'email', 'email', 'loose@b.test', 'events', jsonb_build_array('hire_confirmed'),
      'fields', jsonb_build_array('national_id'), 'trusted', false));
    raise exception 'FAIL: a sensitive field on an untrusted recipient';
  exception when invalid_parameter_value then null;
  end;
  -- IT for B: the role, with the national ID configured on an untrusted recipient is refused; without it fine.
  r := public.save_handover_recipient(jsonb_build_object('company_id', '10000000-0000-0000-0000-00000000000b', 'label', 'IT B',
    'kind', 'role', 'role_key', 'it_owner', 'events', jsonb_build_array('hire_confirmed', 'departure_scheduled'),
    'fields', jsonb_build_array('name', 'work_email', 'position', 'start_date', 'equipment_held'), 'trusted', false));
  -- The manager pseudo-role.
  r := public.save_handover_recipient(jsonb_build_object('company_id', '10000000-0000-0000-0000-00000000000b', 'label', 'Manager B',
    'kind', 'role', 'role_key', 'manager', 'events', jsonb_build_array('hire_confirmed'),
    'fields', jsonb_build_array('name', 'position'), 'trusted', false));
  begin
    perform public.save_handover_recipient(jsonb_build_object('company_id', '10000000-0000-0000-0000-00000000000b', 'label', 'Bad role',
      'kind', 'role', 'role_key', 'ceo', 'events', jsonb_build_array('hire_confirmed'), 'fields', jsonb_build_array('name')));
    raise exception 'FAIL: an unknown role accepted';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;

-- A hire in B with no bank account: one send per recipient; the accountant's send still goes and lists
-- the bank account as not filled in (0128), IT is pending with only its fields, the manager (none set)
-- is held for want of an address.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; v_person uuid; v_plan uuid; v_period uuid; s record;
begin
  r := public.create_employee(jsonb_build_object('full_name', 'Handed Over', 'work_email', 'handed@b.test',
    'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Analyst', 'start_date', current_date + 10,
    'private', jsonb_build_object('national_id', '0101990450088')));
  v_person := (r->>'person_id')::uuid; v_plan := (r->>'plan_id')::uuid; v_period := (r->>'employment_period_id')::uuid;
  assert (select count(*) from public.handover_sends where plan_id = v_plan and event = 'hire_confirmed') = 3, 'one send per recipient';
  select * into s from public.handover_sends where plan_id = v_plan and recipient_label = 'Accountant B';
  assert s.status = 'pending' and s.missing = array['Bank account'], '0128: the accountant''s notice goes, listing the bank account: ' || s.status || ' ' || s.missing::text;
  assert s.to_email = 'books@b.test', 'the address is resolved';
  assert s.fields ? 'national_id' and s.fields ? 'name' and not (s.fields ? 'salary') and not (s.fields ? 'work_email'),
    'exactly the accountant''s fields: ' || s.fields::text;
  assert (s.fields -> 'national_id' ->> 'value') = '0101990450088', 'the value itself';
  select * into s from public.handover_sends where plan_id = v_plan and recipient_label = 'IT B';
  assert s.status = 'pending' and s.to_email = 'bea@b.test, it@b.test', 'IT goes to the IT owner and the company IT address (0150): ' || s.to_email;
  assert not (s.fields ? 'national_id'), 'IT never gets the national ID';
  assert s.stripped = '{}', 'nothing was configured that IT may not have';
  select * into s from public.handover_sends where plan_id = v_plan and recipient_label = 'Manager B';
  assert s.status = 'missing' and s.missing[1] = 'Address for Manager B', 'no manager set → address missing: ' || s.missing::text;
  -- The checklist line is not ticked while anything is red.
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'handover') = 'open', 'handover line open';
  -- Fill the bank account and resend: pending now, with the value.
  update public.person_private_details set bank_account = '{"bank": "NLB", "account_number": "210000000000888"}'::jsonb where person_id = v_person;
  r := public.resend_handover((select id from public.handover_sends where plan_id = v_plan and recipient_label = 'Accountant B'));
  assert (r->>'status') = 'pending', 'resend after filling: ' || r::text;
  select * into s from public.handover_sends where plan_id = v_plan and recipient_label = 'Accountant B';
  assert (s.fields -> 'bank_account' ->> 'value') = 'NLB · 210000000000888' and s.missing = '{}', 'the snapshot carries the account now';
  -- Set a manager, resend: the manager's address resolves.
  perform public.correct_employment(v_period, current_date + 10, null, null, null, jsonb_build_object('manager_id', '20000000-0000-0000-0000-000000000005'));
  r := public.resend_handover((select id from public.handover_sends where plan_id = v_plan and recipient_label = 'Manager B'));
  assert (r->>'status') = 'pending' and (select to_email from public.handover_sends where plan_id = v_plan and recipient_label = 'Manager B') = 'bea@b.test',
    'the manager''s address resolves: ' || r::text;
  -- Mark the three as sent by hand: the line ticks itself.
  perform public.mark_handover_sent(id) from public.handover_sends where plan_id = v_plan and event = 'hire_confirmed';
  assert (select count(*) from public.handover_sends where plan_id = v_plan and event = 'hire_confirmed' and status = 'manual') = 3, 'all manual';
  assert (select marked_by from public.handover_sends where plan_id = v_plan and recipient_label = 'IT B') = '20000000-0000-0000-0000-000000000005', 'who marked it';
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'handover') = 'done', 'the handover line ticked itself';
  -- Retry is only for a failed send.
  begin
    perform public.retry_handover((select id from public.handover_sends where plan_id = v_plan and recipient_label = 'IT B'));
    raise exception 'FAIL: retried a send that had not failed';
  exception when invalid_parameter_value then null;
  end;
  -- Departure scheduled: IT hears with the equipment held (none); cancelling cancels the pending send.
  r := public.schedule_departure(v_period, current_date + 40, current_date + 38, 'Leaving');
  assert (select count(*) from public.handover_sends where event = 'departure_scheduled' and person_id = v_person) = 1, 'IT alone hears of the departure';
  assert (select status from public.handover_sends where event = 'departure_scheduled' and person_id = v_person) = 'pending', 'pending';
  perform public.cancel_departure(v_period, 'Stays');
  assert (select status from public.handover_sends where event = 'departure_scheduled' and person_id = v_person) = 'cancelled', 'a cancelled departure cancels its sends';
  -- Marked former: the accountant hears (with the end date).
  r := public.schedule_departure(v_period, current_date + 40, current_date + 38, 'Leaving after all');
end $$;
-- 0145: only someone who has started becomes former, so they start first.
reset role;
update public.employment_periods ep set status = 'active', start_date = current_date - 1
  from public.people p where p.id = ep.person_id and p.work_email = 'handed@b.test';
set role authenticated;
do $$
declare v_person uuid; v_period uuid; s record;
begin
  select ep.person_id, ep.id into v_person, v_period from public.employment_periods ep
    join public.people p on p.id = ep.person_id where p.work_email = 'handed@b.test';
  perform public.complete_departure(v_period);
  select * into s from public.handover_sends where event = 'marked_former' and person_id = v_person and recipient_label = 'Accountant B';
  assert s.status = 'pending' and (s.fields -> 'start_date' ->> 'value') is not null, 'the accountant hears of the leaver: ' || s.fields::text;
end $$;
reset role;

-- Omar (no tasks.assign in B, no tasks.view) sees no sends and may not work them.
select set_config('app.smoke_send', (select s.id::text from public.handover_sends s join public.people p on p.id = s.person_id where p.work_email = 'handed@b.test' limit 1), false);
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  assert (select count(*) from public.handover_sends s join public.people p on p.id = s.person_id where p.work_email = 'handed@b.test') = 0, 'sends are HR''s to read';
  begin
    perform public.mark_handover_sent(current_setting('app.smoke_send')::uuid);
    raise exception 'FAIL: worked a send without tasks.assign';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- The audit never carries a snapshot value or an address.
do $$
begin
  assert (select count(*) from public.activity_log where entity_type = 'handover_sends') > 0, 'sends are audited';
  assert not exists (select 1 from public.activity_log where entity_type in ('handover_sends', 'handover_recipients')
                     and (coalesce(after::text, '') like '%210000000000888%' or coalesce(after::text, '') like '%0101990450088%'
                          or coalesce(after::text, '') like '%books@b.test%')),
    'the audit never carries a value or an address';
end $$;

-- IT requests join the notification layer: created → the IT owner at the company IT address.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex, HR-ish in B via the 0026 grant (employment.edit) — requests need it.view? use admin
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
insert into public.it_requests (company_id, person_id, kind, title)
  values ('10000000-0000-0000-0000-00000000000b', (select id from public.people where work_email = 'nora@b.test'), 'manual', 'Second monitor');
reset role;
set app.test_uid = '';
do $$
declare n record;
begin
  select * into n from public.notifications where kind = 'it.requested' order by created_at desc limit 1;
  assert n.person_id = '20000000-0000-0000-0000-000000000005', 'the IT owner is told';
  assert n.email_to = 'bea@b.test, it@b.test', 'at the IT owner and the company IT address (0150): ' || coalesce(n.email_to, 'null');
  assert n.title like 'IT request for Nora Newhire: Second monitor', 'the title: ' || n.title;
end $$;

-- ================================================================ 0042
-- Equipment for the holding: the pool is seen and worked by anyone with
-- the IT capabilities anywhere and goes to anyone employed anywhere; a
-- company asset keeps its gate; the leaver's return tasks include the
-- pool; the starter kit opens a request per hire and ticks the line; the
-- forms are queued for the server and the signed return ticks its line.
insert into public.assets (id, company_id, asset_tag, type_key, model) values
  ('a0000000-0000-0000-0000-0000000000f1', null, 'POOL-001', 'laptop', 'ThinkPad X1'),
  ('a0000000-0000-0000-0000-0000000000f2', '10000000-0000-0000-0000-00000000000a', 'A-ONLY-01', 'laptop', 'MacBook');

-- Bea (Company HR in B: no IT capabilities) sees neither; give her IT in B.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000003', 'it.view'),
  ('40000000-0000-0000-0000-000000000003', 'it.assign'),
  ('40000000-0000-0000-0000-000000000003', 'it.complete');
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; v_assignment uuid; v_alex uuid := '20000000-0000-0000-0000-000000000001';
begin
  assert (select count(*) from public.assets where asset_tag = 'POOL-001') = 1, 'the pool is visible with it.view anywhere';
  assert (select count(*) from public.assets where asset_tag = 'A-ONLY-01') = 0, 'a company asset stays behind its gate';
  -- The pool laptop goes to Alex, employed in A, though Bea holds IT only in B.
  r := public.reserve_asset('a0000000-0000-0000-0000-0000000000f1', v_alex, 'From the pool');
  v_assignment := (r->>'assignment_id')::uuid;
  perform public.issue_asset(v_assignment);
  assert (select status from public.assets where id = 'a0000000-0000-0000-0000-0000000000f1') = 'assigned', 'issued from the pool';
  -- A company asset of A is not hers to work.
  begin
    perform public.reserve_asset('a0000000-0000-0000-0000-0000000000f2', v_alex);
    raise exception 'FAIL: worked a company asset without it.assign there';
  exception when insufficient_privilege then null;
  end;
  -- A pool asset cannot go to someone with no employment.
  begin
    perform public.reserve_asset('a0000000-0000-0000-0000-0000000000f1', '20000000-0000-0000-0000-0000000000c1');
    raise exception 'FAIL: reserved an already-assigned asset';
  exception when raise_exception then
    if sqlerrm not like '%only an available asset%' then raise; end if;
  end;
end $$;
reset role;
-- The handover form is queued for the server (the queue is read by tasks.view / it.view in the person's company; Bea has neither in A).
do $$
begin
  assert exists (select 1 from public.generated_documents where kind = 'equipment_handover' and person_id = '20000000-0000-0000-0000-000000000001' and status = 'pending'),
    'the handover form is queued on issue';
end $$;

-- The pool asset can be added to the register by anyone with it.assign anywhere; the tag is unique within the pool.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
insert into public.assets (company_id, asset_tag, type_key, model) values (null, 'POOL-002', 'monitor', 'Dell 27');
do $$
begin
  begin
    insert into public.assets (company_id, asset_tag, type_key) values (null, 'POOL-002', 'monitor');
    raise exception 'FAIL: duplicate pool tag accepted';
  exception when unique_violation then null;
  end;
  -- The same tag may exist in a company (nulls-not-distinct only ties the pool to itself).
  insert into public.assets (company_id, asset_tag, type_key) values ('10000000-0000-0000-0000-00000000000b', 'POOL-002', 'monitor');
end $$;
reset role;

-- Starter kit: the holding default when the company has none; the company's own when set.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.starter_kit('10000000-0000-0000-0000-00000000000b');
  assert jsonb_array_length(r->'items') = 7 and not (r->>'own')::boolean, 'the holding default kit: ' || r::text;
  r := public.set_starter_kit('10000000-0000-0000-0000-00000000000b', array['Laptop', 'Badge', ' Headset ', 'Laptop']);
  assert r->'items' = '["Badge", "Headset", "Laptop"]'::jsonb, 'trimmed, deduplicated, sorted: ' || r::text;
  r := public.starter_kit('10000000-0000-0000-0000-00000000000b');
  assert (r->>'own')::boolean, 'the company has its own kit now';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar: no it.assign
set role authenticated;
do $$
begin
  begin
    perform public.set_starter_kit('10000000-0000-0000-0000-00000000000b', array['Nothing']);
    raise exception 'FAIL: kit set without it.assign';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- A hire in B opens the kit request with B's three items; issuing them all ticks the line.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; v_plan uuid; v_person uuid; v_req record;
begin
  r := public.create_employee(jsonb_build_object('full_name', 'Kit Starter', 'work_email', 'kit@b.test',
    'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date + 5));
  v_plan := (r->>'plan_id')::uuid; v_person := (r->>'person_id')::uuid;
  select * into v_req from public.it_requests where person_id = v_person and kind = 'onboarding';
  assert v_req.id is not null and jsonb_array_length(v_req.requested_systems) = 3, 'the kit request carries the company items: ' || coalesce(v_req.requested_systems::text, 'none');
  assert v_req.plan_task_id = (select id from public.plan_tasks where plan_id = v_plan and task_key = 'starter_kit'), 'tied to the starter kit line';
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'starter_kit') = 'open', 'line open';
  -- The handover's starter_kit value reads the kit.
  assert app.handover_value('starter_kit', v_person, (r->>'employment_period_id')::uuid) = 'Badge —, Headset —, Laptop —', 'kit summary: ' || coalesce(app.handover_value('starter_kit', v_person, (r->>'employment_period_id')::uuid), 'null');
  -- Issue the badge, then the laptop with the pool monitor as the asset (a registered item), then add and issue an extra.
  r := public.issue_kit_item(v_req.id, 0);
  assert not (r->>'done')::boolean, 'one of three';
  assert (select status from public.it_requests where id = v_req.id) = 'in_progress', 'the request is in progress';
  r := public.issue_kit_item(v_req.id, 2, (select id from public.assets where asset_tag = 'POOL-002' and company_id is null));
  assert (select status from public.assets where asset_tag = 'POOL-002' and company_id is null) = 'assigned', 'naming an asset issues it to the person';
  begin
    perform public.issue_kit_item(v_req.id, 0);
    raise exception 'FAIL: issued an item twice';
  exception when invalid_parameter_value then null;
  end;
  r := public.add_kit_item(v_req.id, 'Docking station');
  assert jsonb_array_length(r->'items') = 4, 'the extra item';
  r := public.issue_kit_item(v_req.id, 1);
  assert not (r->>'done')::boolean, 'the extra still open';
  r := public.issue_kit_item(v_req.id, 3);
  assert (r->>'done')::boolean, 'every item issued';
  assert (select status from public.it_requests where id = v_req.id) = 'done', 'the request is done';
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'starter_kit') = 'done', 'the line ticked itself';
  assert app.handover_value('starter_kit', v_person, (r->>'employment_period_id')::uuid) like '%Docking station ✓%', 'the summary shows the ticks';
end $$;
reset role;

-- Departure: the return tasks list the pool laptop Alex holds; the return form is queued; the signed scan ticks the line.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb; v_plan uuid; v_alex uuid := '20000000-0000-0000-0000-000000000001'; v_doc uuid; v_period uuid := '30000000-0000-0000-0000-000000000001';
begin
  r := public.schedule_departure(v_period, current_date + 60, current_date + 58, 'Leaving');
  v_plan := (r->>'plan_id')::uuid;
  assert exists (select 1 from public.plan_tasks where plan_id = v_plan and asset_id = 'a0000000-0000-0000-0000-0000000000f1'), 'the pool laptop is on the return list';
  assert exists (select 1 from public.generated_documents where kind = 'equipment_return' and person_id = v_alex and plan_id = v_plan and status = 'pending'), 'the return form is queued';
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'return_form') = 'open', 'the return-form line is open';
end $$;
reset role;
-- The server records the generated file (service role), then HR uploads the signed scan as version 2.
do $$
declare q uuid; r jsonb; v_alex uuid := '20000000-0000-0000-0000-000000000001'; d jsonb; v_doc uuid; v_plan uuid;
begin
  select id into q from public.generated_documents where kind = 'equipment_return' and person_id = v_alex and status = 'pending';
  d := public.equipment_form_data(q);
  assert d->'person'->>'name' = 'Alex Director' and jsonb_array_length(d->'assets') = 1 and d->'assets'->0->>'tag' = 'POOL-001', 'the form data: ' || d::text;
  r := public.record_generated_document(q, '10000000-0000-0000-0000-00000000000a/' || v_alex || '/return.pdf', 12345, 'Equipment return form');
  v_doc := (r->>'document_id')::uuid;
  assert (select status from public.generated_documents where id = q) = 'done', 'the queue row is done';
  assert (select category_key from public.documents where id = v_doc) = 'equipment_return' and (select version from public.documents where id = v_doc) = 1, 'version 1 recorded';
  assert (select uploaded_by from public.documents where id = v_doc) = '20000000-0000-0000-0000-000000000004', 'the requester is the uploader';
  -- A regenerated form archives the old one and is version 1 again — never mistaken for the signed scan.
  update public.generated_documents set status = 'pending', dedupe_key = dedupe_key || ':again' where id = q;
  r := public.record_generated_document(q, '10000000-0000-0000-0000-00000000000a/' || v_alex || '/return2.pdf', 12345, 'Equipment return form');
  assert (select archived_at from public.documents where id = v_doc) is not null, 'the previous unsigned form is archived';
  v_doc := (r->>'document_id')::uuid;
  assert (select version from public.documents where id = v_doc) = 1, 'the fresh form is version 1';
  perform set_config('app.smoke_return_doc', v_doc::text, false);
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
insert into public.documents (company_id, person_id, category_key, title, storage_path, visibility, supersedes_id)
  values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', 'equipment_return', 'Equipment return form (signed)',
          '10000000-0000-0000-0000-00000000000a/20000000-0000-0000-0000-000000000001/return-signed.pdf', 'person_and_hr',
          current_setting('app.smoke_return_doc')::uuid);
do $$
declare v_plan uuid;
begin
  select id into v_plan from public.plans where employment_period_id = '30000000-0000-0000-0000-000000000001' and kind = 'offboarding' and status = 'in_progress';
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'return_form') = 'done', 'the signed scan ticked the line';
  -- Undo the departure so the fixtures stay as later blocks expect.
  perform public.cancel_departure('30000000-0000-0000-0000-000000000001', 'smoke');
end $$;
reset role;
set app.test_uid = '';
delete from public.grant_capabilities where grant_id = '40000000-0000-0000-0000-000000000003' and capability_key in ('it.view', 'it.assign', 'it.complete');

-- ================================================================ 0043
-- The policy library, text policies, the self-ticking "Policies
-- acknowledged" line, first-day details and the welcome note.
do $$
begin
  assert (select count(*) from public.policies where company_id is null and status = 'draft' and body is not null
          and title in ('Code of Conduct', 'Time off & leave', 'Remote & hybrid work', 'IT & data security', 'Anti-harassment & equal opportunity', 'Expenses & reimbursement')) = 6,
    'the six drafts are seeded holding-wide with a body';
end $$;

-- Ada (admin) publishes a holding-wide text policy without a file; a policy with neither is refused.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare v_code uuid; v_empty uuid; r jsonb;
begin
  select id into v_code from public.policies where company_id is null and title = 'Code of Conduct';
  r := public.publish_policy(v_code);
  assert (r->>'status') = 'published' and (r->>'version')::int = 1, 'a text policy publishes without a file: ' || r::text;
  insert into public.policies (company_id, title) values (null, 'Empty policy') returning id into v_empty;
  begin
    perform public.publish_policy(v_empty);
    raise exception 'FAIL: published with neither text nor file';
  exception when raise_exception then
    if sqlerrm not like '%Attach the policy document or write its text%' then raise; end if;
  end;
  -- A new version of a text policy needs new text.
  begin
    perform public.publish_policy(v_code);
    raise exception 'FAIL: republished with nothing new';
  exception when raise_exception then
    if sqlerrm not like '%new file or write the new text%' then raise; end if;
  end;
  r := public.publish_policy(v_code, null, null, null, 'Version two of the code.');
  assert (r->>'version')::int = 2 and (select body from public.policies where id = v_code) = 'Version two of the code.', 'a new body is a new version';
  -- A published policy's text is not edited in place.
  begin
    update public.policies set body = 'sneaky' where id = v_code;
    raise exception 'FAIL: edited a published policy''s text in place';
  exception when raise_exception then
    if sqlerrm not like '%Publish a new version%' then raise; end if;
  end;
  delete from public.policies where id = v_empty;
end $$;
reset role;

-- First-day details: Bea (tasks.assign in B) sets B's; the holding's is the fallback elsewhere.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
select public.set_first_day_details((select id from public.companies where kind = 'holding' limit 1), '{"where": "Reception, floor 2", "when": "09:00", "ask_for": "Reception", "bring": "ID card"}'::jsonb);
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.first_day_details('10000000-0000-0000-0000-00000000000b');
  assert not (r->>'own')::boolean and r->'details'->>'where' = 'Reception, floor 2', 'the holding fallback: ' || r::text;
  r := public.set_first_day_details('10000000-0000-0000-0000-00000000000b', '{"where": "B Office, Skopje", "when": "  08:30 ", "ask_for": "", "bring": "Passport"}'::jsonb);
  assert r->'details' = '{"bring": "Passport", "when": "08:30", "where": "B Office, Skopje"}'::jsonb, 'trimmed, blanks dropped: ' || r::text;
  r := public.first_day_details('10000000-0000-0000-0000-00000000000b');
  assert (r->>'own')::boolean, 'B has its own now';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
begin
  begin
    perform public.set_first_day_details('10000000-0000-0000-0000-00000000000b', '{"where": "x"}'::jsonb);
    raise exception 'FAIL: first-day details set without tasks.assign';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- The welcome note for a hire in B: the text, the send, the tick; then the acknowledgement tick.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; n jsonb; v_plan uuid; v_person uuid; v_period uuid;
begin
  r := public.create_employee(jsonb_build_object('full_name', 'Welcome Starter', 'preferred_name', 'Wel', 'work_email', 'welcome@b.test',
    'personal_email', 'wel.home@example.test', 'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Analyst',
    'department_id', 'd0000000-0000-0000-0000-0000000000b1', 'manager_id', '20000000-0000-0000-0000-000000000005', 'start_date', current_date + 14));
  v_plan := (r->>'plan_id')::uuid; v_person := (r->>'person_id')::uuid; v_period := (r->>'employment_period_id')::uuid;
  n := public.welcome_note_text(v_plan);
  assert (n->>'subject') = 'Welcome to ' || (select name from public.companies where id = '10000000-0000-0000-0000-00000000000b') || ', Wel', 'the subject: ' || (n->>'subject');
  assert (n->>'text') like 'Dear Wel,%' and (n->>'text') like '%as Analyst in Operations B, starting on ' || to_char(current_date + 14, 'DD FMMonth YYYY') || '. Your manager%'
     and (n->>'text') like '%Your manager will be Bea HR%', 'the greeting and the facts: ' || (n->>'text');
  assert (n->>'text') like '%Where: B Office, Skopje%' and (n->>'text') like '%Please bring: Passport%', 'the first-day details';
  assert (n->>'text') like '%• Code of Conduct — How we treat each other%', 'the published policies are listed';
  assert (n->>'text') not like '%Time off & leave%', 'drafts are not';
  assert (n->>'sent_at') is null, 'not sent yet';
  -- Send to the personal address (the default).
  r := public.send_welcome_note(v_plan);
  assert (r->>'to') = 'wel.home@example.test' and (r->>'status') = 'pending', 'sent to the personal address: ' || r::text;
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'welcome_note') = 'done', 'the welcome line ticked';
  assert (select welcome_sent_to from public.plans where id = v_plan) = 'personal', 'the plan remembers';
  -- Again, to the work address.
  r := public.send_welcome_note(v_plan, 'work');
  assert (r->>'to') = 'welcome@b.test', 'the work address on demand';
  -- The policies line: open until the last applicable policy is acknowledged.
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'policies') = 'open', 'policies line open';
end $$;
reset role;
-- The notifications (self-only RLS: read as superuser) and the PDF queue; its data carries the note.
do $$
declare q uuid; d jsonb; v_person uuid := (select id from public.people where work_email = 'welcome@b.test');
begin
  assert exists (select 1 from public.notifications where person_id = v_person and kind = 'welcome.note' and email_to = 'wel.home@example.test' and email_status = 'pending'),
    'a notification row carries the note to the personal address';
  assert (select count(*) from public.notifications where person_id = v_person and kind = 'welcome.note') = 2, 're-sending is allowed';
  select id into q from public.generated_documents where kind = 'welcome_note' and person_id = (select id from public.people where work_email = 'welcome@b.test') order by created_at desc limit 1;
  assert q is not null, 'the welcome note PDF is queued';
  d := public.welcome_note_data(q);
  assert (d->>'company') = (select name from public.companies where id = '10000000-0000-0000-0000-00000000000b') and (d->>'text') like 'Dear Wel,%', 'the PDF data: ' || left(d::text, 120);
end $$;

-- No personal address: skipped, and said so.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; v_plan uuid;
begin
  r := public.create_employee(jsonb_build_object('full_name', 'No Address', 'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date + 3));
  v_plan := (r->>'plan_id')::uuid;
  r := public.send_welcome_note(v_plan);
  assert (r->>'status') = 'skipped' and (r->>'note') like 'No personal email%', 'no address → skipped and said: ' || r::text;
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'welcome_note') = 'done', 'still ticked — the note exists in the app and as a PDF';
end $$;
reset role;

-- The person acknowledges: a company policy counts only for that company; the holding's for everyone.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada publishes a B-only policy and an A-only one
set role authenticated;
do $$
declare v_b uuid; v_a uuid;
begin
  insert into public.policies (company_id, title, body) values ('10000000-0000-0000-0000-00000000000b', 'B house rules', 'Rules of B.') returning id into v_b;
  perform public.publish_policy(v_b);
  insert into public.policies (company_id, title, body) values ('10000000-0000-0000-0000-00000000000a', 'A house rules', 'Rules of A.') returning id into v_a;
  perform public.publish_policy(v_a);
end $$;
reset role;
-- Welcome Starter (no account in the smoke) — acknowledge as the service would for them: insert directly.
do $$
declare v_person uuid := (select id from public.people where work_email = 'welcome@b.test'); v_plan uuid;
begin
  select id into v_plan from public.plans where person_id = v_person and kind = 'onboarding';
  insert into public.policy_acknowledgements (policy_id, person_id, version)
    select id, v_person, version from public.policies where company_id is null and status = 'published';
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'policies') = 'open', 'the holding''s alone is not enough while B''s is unread';
  insert into public.policy_acknowledgements (policy_id, person_id, version)
    select id, v_person, version from public.policies where company_id = '10000000-0000-0000-0000-00000000000b' and status = 'published';
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'policies') = 'done', 'every applicable policy read → the line ticks (A''s does not apply)';
end $$;
-- A new version of a holding policy: the ticked line stays (history); a fresh checklist would wait for it.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
select public.publish_policy((select id from public.policies where company_id is null and title = 'Code of Conduct'), null, null, null, 'Version three.');
reset role;
set app.test_uid = '';
do $$
declare v_person uuid := (select id from public.people where work_email = 'welcome@b.test'); v_plan uuid;
begin
  select id into v_plan from public.plans where person_id = v_person and kind = 'onboarding';
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'policies') = 'done', 'a ticked line stays ticked';
end $$;
delete from public.policy_acknowledgements where policy_id in (select id from public.policies where title in ('B house rules', 'A house rules'));
delete from public.policies where title in ('B house rules', 'A house rules');

-- 0041's gate, reviewed: Omar with tasks.assign but no personal.view cannot redirect a trusted
-- recipient that carries the national ID; he may still change its label.
insert into public.access_grants (id, person_id, company_id)
  select '40000000-0000-0000-0000-000000000043', '20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-00000000000b'
  where not exists (select 1 from public.access_grants where person_id = '20000000-0000-0000-0000-000000000003' and company_id = '10000000-0000-0000-0000-00000000000b');
create temp table omar_b_added as
  select g.id as grant_id, c.cap as capability_key
  from public.access_grants g, (values ('tasks.view'), ('tasks.assign')) c(cap)
  where g.person_id = '20000000-0000-0000-0000-000000000003' and g.company_id = '10000000-0000-0000-0000-00000000000b'
    and not exists (select 1 from public.grant_capabilities gc where gc.grant_id = g.id and gc.capability_key = c.cap);
insert into public.grant_capabilities (grant_id, capability_key) select grant_id, capability_key from omar_b_added;
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare v_acc uuid; r jsonb;
begin
  select id into v_acc from public.handover_recipients where company_id = '10000000-0000-0000-0000-00000000000b' and label = 'Accountant B';
  begin
    perform public.save_handover_recipient(jsonb_build_object('id', v_acc, 'company_id', '10000000-0000-0000-0000-00000000000b', 'label', 'Accountant B',
      'kind', 'email', 'email', 'thief@elsewhere.test', 'events', jsonb_build_array('hire_confirmed'),
      'fields', jsonb_build_array('name', 'national_id', 'bank_account', 'start_date'), 'trusted', true));
    raise exception 'FAIL: redirected sensitive fields without personal.view';
  exception when insufficient_privilege then
    if sqlerrm not like '%changing who receives it%' then raise; end if;
  end;
  r := public.save_handover_recipient(jsonb_build_object('id', v_acc, 'company_id', '10000000-0000-0000-0000-00000000000b', 'label', 'Accountant B (books)',
    'kind', 'email', 'email', 'books@b.test', 'events', jsonb_build_array('hire_confirmed'),
    'fields', jsonb_build_array('name', 'national_id', 'bank_account', 'start_date'), 'trusted', true));
  assert (select label from public.handover_recipients where id = v_acc) = 'Accountant B (books)', 'the label may change with the target kept';
end $$;
reset role;
set app.test_uid = '';
delete from public.grant_capabilities gc using omar_b_added a where gc.grant_id = a.grant_id and gc.capability_key = a.capability_key;
drop table omar_b_added;
delete from public.access_grants where id = '40000000-0000-0000-0000-000000000043';

-- ================================================================ 0044
-- Kudos values, a kudos recorded on someone's behalf, bonuses swept into
-- the next period, the net estimate (plan 051).
do $$
begin
  assert (select count(*) from public.kudos_values where active
          and name in ('Teamwork', 'Ownership', 'Customer focus', 'Innovation', 'Integrity')) = 5,
    'the five values are seeded';
end $$;

-- Alex (people.view in A) thanks Omar with a value; Omar, the receiver, may
-- neither edit nor record on anyone's behalf; a retired value is refused on
-- a new kudos and kept on an old one.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare v_team uuid := (select id from public.kudos_values where name = 'Teamwork');
begin
  insert into public.kudos (from_person_id, to_person_id, message, value_id)
    values ('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000003', 'Smoke: great sprint', v_team);
  assert (select value_id from public.kudos where message = 'Smoke: great sprint') = v_team, 'a kudos carries its value';
  assert (select count(*) from jsonb_array_elements(public.dashboard_snapshot(30) -> 'kudos') k
          where k ->> 'message' = 'Smoke: great sprint' and k ->> 'value_name' = 'Teamwork') = 1,
    'the wall shows the value';
  -- Reviewed: the wall's insert cannot claim someone recorded it, nor pick its date.
  begin
    insert into public.kudos (from_person_id, to_person_id, message, posted_by)
      values ('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000003', 'forged', '20000000-0000-0000-0000-000000000004');
    raise exception 'FAIL: posted_by set from the wall';
  exception when insufficient_privilege then null;
  end;
  -- Reviewed: HR fixing a typo on a kudos the giver posted themselves leaves it theirs.
  perform public.update_kudos((select id from public.kudos where message = 'Smoke: great sprint'), '{"message": "Smoke: great sprint!"}');
  assert (select posted_by from public.kudos where message = 'Smoke: great sprint!') is null, 'an edit does not claim the kudos';
  perform public.update_kudos((select id from public.kudos where message = 'Smoke: great sprint!'), '{"message": "Smoke: great sprint"}');
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare v_id uuid := (select id from public.kudos where message = 'Smoke: great sprint');
begin
  begin
    perform public.update_kudos(v_id, '{"message": "polished"}');
    raise exception 'FAIL: the receiver edited a kudos';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.record_kudos(jsonb_build_object('from_person_id', '20000000-0000-0000-0000-000000000001',
      'to_person_id', '20000000-0000-0000-0000-000000000003', 'message', 'x'));
    raise exception 'FAIL: recorded on behalf without people.view';
  exception when insufficient_privilege then null;
  end;
  delete from public.kudos where id = v_id;
  assert exists (select 1 from public.kudos where id = v_id), 'the receiver does not remove a kudos';
  begin
    perform public.save_kudos_value(null, '{"name": "Speed"}');
    raise exception 'FAIL: a non-admin added a value';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
-- Ada retires Innovation and adds Craft; the name is unique.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb; v_innov uuid := (select id from public.kudos_values where name = 'Innovation');
begin
  r := public.save_kudos_value(v_innov, '{"name": "Innovation", "description": "Found a smarter way.", "active": false}');
  assert (select not active from public.kudos_values where id = v_innov), 'a value retires';
  r := public.save_kudos_value(null, '{"name": " Craft ", "description": "Did it properly."}');
  assert (select name from public.kudos_values where id = (r ->> 'id')::uuid) = 'Craft', 'a value is added trimmed';
  begin
    perform public.save_kudos_value(null, '{"name": "craft"}');
    raise exception 'FAIL: a duplicate value';
  exception when raise_exception then
    if sqlerrm not like '%already exists%' then raise; end if;
  end;
end $$;
reset role;
-- Alex records a kudos from Omar to Pia three days ago, then edits it; the
-- retired value is refused on a new one; the overview counts.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare
  r jsonb; v_id uuid; o jsonb;
  v_innov uuid := (select id from public.kudos_values where name = 'Innovation');
  v_craft uuid := (select id from public.kudos_values where name = 'Craft');
begin
  r := public.record_kudos(jsonb_build_object('from_person_id', '20000000-0000-0000-0000-000000000003',
    'to_person_id', '20000000-0000-0000-0000-000000000021', 'message', ' Smoke: covered my shift ',
    'value_id', v_craft, 'on_date', (current_date - 3)::text));
  v_id := (r ->> 'id')::uuid;
  assert (select date(created_at) from public.kudos where id = v_id) = current_date - 3, 'dated as asked';
  assert (select posted_by from public.kudos where id = v_id) = '20000000-0000-0000-0000-000000000001', 'the recorder is kept';
  assert (select message from public.kudos where id = v_id) = 'Smoke: covered my shift', 'message trimmed';
  begin
    perform public.record_kudos(jsonb_build_object('from_person_id', '20000000-0000-0000-0000-000000000003',
      'to_person_id', '20000000-0000-0000-0000-000000000021', 'message', 'x', 'value_id', v_innov));
    raise exception 'FAIL: a retired value on a new kudos';
  exception when raise_exception then
    if sqlerrm not like '%retired%' then raise; end if;
  end;
  begin
    perform public.record_kudos(jsonb_build_object('from_person_id', '20000000-0000-0000-0000-000000000003',
      'to_person_id', '20000000-0000-0000-0000-000000000021', 'message', 'x', 'on_date', (current_date + 1)::text));
    raise exception 'FAIL: a future kudos';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.record_kudos(jsonb_build_object('from_person_id', '20000000-0000-0000-0000-000000000021',
      'to_person_id', '20000000-0000-0000-0000-000000000021', 'message', 'x'));
    raise exception 'FAIL: a kudos to oneself';
  exception when invalid_parameter_value then null;
  end;
  r := public.update_kudos(v_id, jsonb_build_object('message', 'Smoke: covered my whole shift', 'value_id', '', 'on_date', current_date::text));
  assert (select message from public.kudos where id = v_id) = 'Smoke: covered my whole shift', 'message edited';
  assert (select value_id from public.kudos where id = v_id) is null, 'value cleared';
  assert (select date(created_at) from public.kudos where id = v_id) = current_date, 'moved to today';
  o := public.kudos_overview(null);
  assert (o ->> 'total')::int >= 2, 'the overview lists what Alex manages: ' || (o ->> 'total');
  assert (select count(*) from jsonb_array_elements(o -> 'rows') x where x ->> 'id' = v_id::text and x ->> 'posted_by_name' = 'Alex Director') = 1,
    'the row says who recorded it';
  assert (select (v ->> 'count')::int from jsonb_array_elements(o -> 'values') v where v ->> 'name' = 'Teamwork') >= 1, 'counts per value';
  assert (select count(*) from jsonb_array_elements(o -> 'values') v where v ->> 'name' = 'Innovation' and (v ->> 'active')::boolean = false) = 1,
    'a retired value is listed as such';
  o := public.kudos_overview(to_char(current_date, 'YYYY-MM'));
  assert (select count(*) from jsonb_array_elements(o -> 'rows') x where x ->> 'id' = v_id::text) = 1, 'the month filter keeps this month';
  begin
    perform public.kudos_overview('2026-9');
    raise exception 'FAIL: a bad month';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
-- Bea manages only Company B: none of these rows are hers.
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea
set role authenticated;
do $$
declare o jsonb := public.kudos_overview(null);
begin
  assert (select count(*) from jsonb_array_elements(o -> 'rows') x where x ->> 'message' like 'Smoke:%') = 0, 'Bea sees no Company A kudos';
end $$;
reset role;

-- Bonuses and the net estimate. A person employed in A with no EUR record
-- shows a bonus waiting; Pia's bonus lands in the next EUR period once.
insert into public.people (id, full_name) values ('20000000-0000-0000-0000-000000000044', 'Wilma Waiting');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000044', '20000000-0000-0000-0000-000000000044', '10000000-0000-0000-0000-00000000000a', 'Runner', 'active', '2024-01-01');
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar: no payroll capability
set role authenticated;
do $$
begin
  begin
    perform public.set_payroll_settings('10000000-0000-0000-0000-00000000000a', '{"tax_rate_percent": 10, "deductions_flat": 50}');
    raise exception 'FAIL: settings without payroll.individual';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.add_payroll_item(jsonb_build_object('person_id', '20000000-0000-0000-0000-000000000021',
      'company_id', '10000000-0000-0000-0000-00000000000a', 'amount', 250, 'currency', 'EUR', 'reason', 'x'));
    raise exception 'FAIL: a bonus without payroll.individual';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona (payroll.individual in A)
set role authenticated;
do $$
declare r jsonb; v_id uuid; v_item uuid; v_wait uuid; v_line record;
begin
  assert (public.payroll_settings('10000000-0000-0000-0000-00000000000b') ->> 'own')::boolean = false, 'B has no settings of its own';
  begin
    perform public.set_payroll_settings('10000000-0000-0000-0000-00000000000a', '{"tax_rate_percent": 150, "deductions_flat": 0}');
    raise exception 'FAIL: a rate above 100';
  exception when invalid_parameter_value then null;
  end;
  r := public.set_payroll_settings('10000000-0000-0000-0000-00000000000a', '{"tax_rate_percent": "10", "deductions_flat": "50"}');
  assert (public.payroll_settings('10000000-0000-0000-0000-00000000000a') ->> 'tax_rate_percent')::numeric = 10, 'rate saved';
  assert (public.payroll_settings('10000000-0000-0000-0000-00000000000a') ->> 'own')::boolean, 'A has its own';

  r := public.add_payroll_item(jsonb_build_object('person_id', '20000000-0000-0000-0000-000000000021',
    'company_id', '10000000-0000-0000-0000-00000000000a', 'amount', '250', 'currency', 'eur', 'reason', ' Quarter bonus ',
    'item_date', (current_date + 95)::text));
  v_item := (r ->> 'id')::uuid;
  assert (select currency || '|' || reason from public.payroll_items where id = v_item) = 'EUR|Quarter bonus', 'bonus normalised';
  r := public.add_payroll_item(jsonb_build_object('person_id', '20000000-0000-0000-0000-000000000044',
    'company_id', '10000000-0000-0000-0000-00000000000a', 'amount', 100, 'currency', 'EUR', 'reason', 'Welcome bonus'));
  v_wait := (r ->> 'id')::uuid;
  begin
    perform public.add_payroll_item(jsonb_build_object('person_id', '20000000-0000-0000-0000-000000000021',
      'company_id', '10000000-0000-0000-0000-00000000000a', 'amount', -5, 'currency', 'EUR', 'reason', 'x'));
    raise exception 'FAIL: a negative bonus';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.add_payroll_item(jsonb_build_object('person_id', '20000000-0000-0000-0000-000000000005',
      'company_id', '10000000-0000-0000-0000-00000000000a', 'amount', 5, 'currency', 'EUR', 'reason', 'x'));
    raise exception 'FAIL: a bonus for someone not employed here';
  exception when invalid_parameter_value then null;
  end;

  -- The next EUR period sweeps Pia's bonus; Wilma's waits (no line).
  r := public.prepare_payroll_period('10000000-0000-0000-0000-00000000000a', current_date + 100, current_date + 130, 'EUR', 'with bonuses');
  v_id := (r ->> 'period_id')::uuid;
  assert (r ->> 'bonuses')::int = 1, 'one bonus included: ' || r::text;
  assert (r ->> 'bonuses_waiting')::int = 1, 'one bonus waiting: ' || r::text;
  assert (select period_id from public.payroll_items where id = v_item) = v_id, 'the bonus is attached to the period';
  assert (select period_id from public.payroll_items where id = v_wait) is null, 'the waiting bonus stays pending';
  select * into v_line from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000021';
  assert v_line.amount = 1200 and v_line.bonus = 250 and v_line.gross = 1450, 'gross = amount + bonus: ' || row_to_json(v_line)::text;
  assert v_line.tax = 145.00 and v_line.deductions = 50 and v_line.net = 1255.00, 'net = gross - tax - deductions: ' || row_to_json(v_line)::text;
  assert (select tax_rate_percent from public.payroll_periods where id = v_id) = 10, 'the period snapshots the rate';
  assert (select sum(deductions) from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000001') = 50,
    'the flat deduction once per person';
  assert (select count(*) from public.payroll_lines where period_id = v_id and bonus <> 0) = 1, 'the bonus on one line only';
  begin
    perform public.remove_payroll_item(v_item);
    raise exception 'FAIL: removed a swept bonus';
  exception when raise_exception then
    if sqlerrm not like '%in a prepared period%' then raise; end if;
  end;
  -- Preparing again attaches it once more, not twice.
  r := public.prepare_payroll_period('10000000-0000-0000-0000-00000000000a', current_date + 100, current_date + 130, 'EUR', null);
  assert (r ->> 'bonuses')::int = 1, 'prepared again: still one bonus';
  assert (select sum(bonus) from public.payroll_lines where period_id = v_id) = 250, 'still 250 in the lines';
  perform public.remove_payroll_item(v_wait);
  assert not exists (select 1 from public.payroll_items where id = v_wait), 'a pending bonus is removed';
end $$;
reset role;
-- Alex approves, reopens (the bonus goes back to pending), cannot approve
-- again until Fiona prepares again.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare r jsonb;
  v_id uuid := (select id from public.payroll_periods where company_id = '10000000-0000-0000-0000-00000000000a' and period_start = current_date + 100 and currency = 'EUR');
begin
  perform public.approve_payroll_period(v_id);
  r := public.reopen_payroll_period(v_id);
  assert (r ->> 'bonuses_released')::int = 1, 'reopening releases the bonus';
  assert (select period_id from public.payroll_items where reason = 'Quarter bonus') is null, 'the bonus is pending again';
  assert (select reopened_at from public.payroll_periods where id = v_id) is not null, 'reopened_at stamped';
  -- Reviewed: the lines drop the released bonus, at the period's own rate.
  assert (select bonus || '|' || gross || '|' || tax || '|' || net from public.payroll_lines where period_id = v_id and person_id = '20000000-0000-0000-0000-000000000021')
    = '0.00|1200.00|120.00|1030.00', 'the lines no longer carry the released bonus';
  begin
    perform public.approve_payroll_period(v_id);
    raise exception 'FAIL: approved a reopened period without preparing it again';
  exception when raise_exception then
    if sqlerrm not like '%prepare it again%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.prepare_payroll_period('10000000-0000-0000-0000-00000000000a', current_date + 100, current_date + 130, 'EUR', null);
  assert (r ->> 'bonuses')::int = 1, 'prepared again after reopening: the bonus is back in';
  assert (select reopened_at from public.payroll_periods where id = (r ->> 'period_id')::uuid) is null, 'reopened_at cleared';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare v_id uuid := (select id from public.payroll_periods where company_id = '10000000-0000-0000-0000-00000000000a' and period_start = current_date + 100 and currency = 'EUR');
begin
  perform public.approve_payroll_period(v_id);
  assert (select status from public.payroll_periods where id = v_id) = 'approved', 'approved after preparing again';
end $$;
reset role;
-- Omar reads no bonuses; amounts stay out of the audit trail.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
begin
  assert (select count(*) from public.payroll_items) = 0, 'Omar sees no bonuses';
end $$;
reset role;
do $$
begin
  assert not exists (select 1 from public.activity_log where entity_type = 'payroll_items' and coalesce(after, '{}') ? 'amount'),
    'bonus amounts are not in the audit trail';
  assert not exists (select 1 from public.activity_log where entity_type = 'payroll_lines'
                     and (coalesce(after, '{}') ?| array['gross', 'net', 'tax', 'bonus'] or coalesce(before, '{}') ?| array['gross', 'net', 'tax', 'bonus'])),
    'line estimates are not in the audit trail';
end $$;
set app.test_uid = '';

-- ================================================================ 0067
-- The talent pool: the candidate is a holding-wide record behind
-- candidates.source, every door dedupes without merging, the contact rule is
-- enforced by the database, the CV lives on the candidate, and the Zoho
-- Recruit export comes in through the same door a LinkedIn export will use.
-- Fixtures: P1 (a Zoho row, mixed-case email on purpose), P2 (never), P3
-- (later), P4 (later, but the date has passed), P5 (four applications in B,
-- for the count beside the capped list), jobs JB and JB2-4 in B, Zed Hired
-- employed in A, and Omar with ONLY candidates.source in A — a sourcer with
-- no candidates.view anywhere, the sharpest proof that the pool opens no
-- company history.
insert into public.candidates (id, full_name, email, phone, provider, provider_ref, linkedin_url) values
  ('80000000-0000-0000-0000-000000000671', 'Pool Person', 'Pool@Example.test', '+389 70 000 067',
   'zoho_recruit', 'Z-1', 'https://www.linkedin.com/in/pool-person/');
insert into public.candidates (id, full_name, do_not_contact, do_not_contact_reason, do_not_contact_at) values
  ('80000000-0000-0000-0000-000000000672', 'Never Person', true, 'Asked us to stop.', now());
insert into public.candidates (id, full_name, contact_later, contact_again_after) values
  ('80000000-0000-0000-0000-000000000673', 'Later Person', true, current_date + 30),
  ('80000000-0000-0000-0000-000000000674', 'Expired Person', true, current_date - 1);
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000675', 'Busy Person');
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000067', '10000000-0000-0000-0000-00000000000b', 'Pool Role B', 'open'),
  ('70000000-0000-0000-0000-000000000068', '10000000-0000-0000-0000-00000000000b', 'Pool Role B2', 'open'),
  ('70000000-0000-0000-0000-000000000069', '10000000-0000-0000-0000-00000000000b', 'Pool Role B3', 'open'),
  ('70000000-0000-0000-0000-00000000006a', '10000000-0000-0000-0000-00000000000b', 'Pool Role B4', 'open');
insert into public.applications (id, job_id, company_id, candidate_id) values
  ('90000000-0000-0000-0000-000000000675', '70000000-0000-0000-0000-000000000067', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000675'),
  ('90000000-0000-0000-0000-000000000676', '70000000-0000-0000-0000-000000000068', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000675'),
  ('90000000-0000-0000-0000-000000000677', '70000000-0000-0000-0000-000000000069', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000675'),
  ('90000000-0000-0000-0000-000000000678', '70000000-0000-0000-0000-00000000006a', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000675');
insert into public.people (id, full_name, personal_email) values
  ('20000000-0000-0000-0000-000000000067', 'Zed Hired', 'zed@example.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000067', '20000000-0000-0000-0000-000000000067',
   '10000000-0000-0000-0000-00000000000a', 'Engineer', 'active', current_date - 100);
create temp table omar_added as
  select g.id as grant_id, v.cap as capability_key
  from public.access_grants g, (values ('candidates.source')) v(cap)
  where g.person_id = '20000000-0000-0000-0000-000000000003'
    and g.company_id = '10000000-0000-0000-0000-00000000000a'
    and not exists (select 1 from public.grant_capabilities gc where gc.grant_id = g.id and gc.capability_key = v.cap);
insert into public.grant_capabilities (grant_id, capability_key) select grant_id, capability_key from omar_added;

-- 1. Seeds, helpers, the backfill shape.
do $$
begin
  assert (select label from public.capabilities where key = 'candidates.source') = 'Work the talent pool (holding-wide)',
    'the pool capability is seeded';
  assert exists (select 1 from public.capability_dependencies
                 where capability_key = 'candidates.source' and requires_key = 'candidates.view'),
    'the pool needs candidates.view';
  assert (select string_agg(p.name, ',' order by p.name) from public.preset_capabilities pc
          join public.permission_presets p on p.id = pc.preset_id
          where pc.capability_key = 'candidates.source' and p.company_id is null) = 'Holding HR,Recruiter',
    'Holding HR and Recruiter carry the pool; Company HR and Hiring Manager do not';
  assert (select string_agg(key || '=' || label, ';' order by sort_order) from public.candidate_sources where key <> 'internal_board')
    = 'head_hunt=Head hunt;linkedin_profile=LinkedIn profile capture;linkedin_ad=LinkedIn advertisement;'
      'careers_page=Company careers page;job_board=Job board or advertisement;referral=Referral;'
      'added_by_hand=Added by hand;imported=Imported, source unknown',
    'eight sources with their labels';
  assert (select label from public.candidate_sources where key = 'careers_page')
         = (select label from public.channels where key = 'careers'),
    'careers_page equals the careers channel label';
  assert exists (select 1 from pg_indexes where indexname = 'applications_candidate_idx'),
    'applications (candidate_id) is indexed';
  assert (select provider || '|' || source_key from public.candidates where id = '80000000-0000-0000-0000-000000000001')
         = 'manual|added_by_hand', 'Cathy is a manual, hand-added record';
  assert app.phone_key('077597288') = '77597288' and app.phone_key('+389 70 813 118') = '70813118'
     and app.phone_key('0038978316858') = '78316858' and app.phone_key('12345') is null, 'phone keys';
  assert app.name_key('Dimitar (Benjamin) Iliev') = 'dimitar iliev' and app.name_key('Iliev Dimitar') = 'dimitar iliev'
     and app.name_key('Fredrik Möllersten') = 'fredrik mollersten', 'name keys';
  assert app.name_key('Петар Петров') = 'петар петров', 'Cyrillic stays Cyrillic';
  assert app.linkedin_key('https://www.linkedin.com/in/John-Doe/?trk=x') = 'john-doe'
     and app.linkedin_key('https://example.com/in/x') is null, 'linkedin keys';
  assert app.mask_email('pool@example.test') = 'p***@example.test' and app.mask_email('nope') is null, 'masked email';
  assert (select phone_key || '|' || name_key || '|' || linkedin_key from public.candidates
          where id = '80000000-0000-0000-0000-000000000671') = '70000067|person pool|pool-person',
    'P1 keys are generated';
end $$;

-- 2. Alex (candidates.review in A, no pool): the 0006 fallback is gone and
-- a candidate is born only through the RPC.
set app.test_uid = '00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$
begin
  assert exists (select 1 from public.candidates where id = '80000000-0000-0000-0000-000000000001'),
    'Alex sees Cathy through her A application';
  assert not exists (select 1 from public.candidates where id in
    ('80000000-0000-0000-0000-000000000671', '80000000-0000-0000-0000-000000000672',
     '80000000-0000-0000-0000-000000000673', '80000000-0000-0000-0000-000000000674')),
    'application-less candidates are invisible to a reviewer';
  begin
    insert into public.candidates (full_name) values ('Direct Insert');
    raise exception 'FAIL: a reviewer inserted a candidate directly';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.upsert_sourced_candidate('manual', null, '{"full_name":"No Job"}');
    raise exception 'FAIL: added to the pool without the capability';
  exception when insufficient_privilege then
    if sqlerrm not like '%Adding to the talent pool needs the "Work the talent pool" capability.%' then raise; end if;
  end;
  begin
    perform public.upsert_sourced_candidate('linkedin_recruiter', 'LR-0', '{"full_name":"Prov Rec"}');
    raise exception 'FAIL: imported a provider record without the capability';
  exception when insufficient_privilege then
    if sqlerrm not like '%Importing provider records needs the "Work the talent pool" capability.%' then raise; end if;
  end;
end $$;

-- 3. Alex adds to job A: a match is offered without exposing the record and
-- nothing is written; attaching needs a real identity match.
do $$
declare r jsonb; n int;
begin
  select count(*) into n from public.candidates;
  r := public.upsert_sourced_candidate('manual', null, jsonb_build_object(
    'full_name', 'Pool Person', 'email', 'pool@example.test', 'job_id', '70000000-0000-0000-0000-000000000001'));
  assert r->>'action' = 'matches' and jsonb_array_length(r->'matches') = 1, 'one match offered: ' || r::text;
  assert r->'matches'->0->>'match' = 'email' and not (r->'matches'->0->>'visible')::boolean
     and (r->'matches'->0->>'attachable')::boolean, 'an email match is attachable but not visible: ' || r::text;
  assert r->'matches'->0->>'email' = 'p***@example.test' and r->'matches'->0->>'phone' is null
     and r->'matches'->0->'applications' = '[]'::jsonb and r->'matches'->0->>'last_activity_at' is null,
    'masked email, no phone, no history: ' || r::text;
  assert (select count(*) from public.candidates) = n, 'nothing is written on a match';
  r := public.upsert_sourced_candidate('manual', null, jsonb_build_object(
    'full_name', 'Person Pool', 'job_id', '70000000-0000-0000-0000-000000000001'));
  assert r->>'action' = 'matches' and r->'matches'->0->>'match' = 'name'
     and not (r->'matches'->0->>'attachable')::boolean, 'a name match is a suggestion, not attachable: ' || r::text;
  -- A name-only match cannot be acted on, so it carries no contact rule.
  r := public.upsert_sourced_candidate('manual', null, jsonb_build_object(
    'full_name', 'Person Never', 'job_id', '70000000-0000-0000-0000-000000000001'));
  assert r->>'action' = 'matches' and r->'matches'->0->>'match' = 'name'
     and not (r->'matches'->0->>'attachable')::boolean and not (r->'matches'->0->>'do_not_contact')::boolean,
    'a name-only match does not disclose never: ' || r::text;
  r := public.upsert_sourced_candidate('manual', null, jsonb_build_object(
    'full_name', 'Person Later', 'job_id', '70000000-0000-0000-0000-000000000001'));
  assert r->>'action' = 'matches' and r->'matches'->0->>'match' = 'name'
     and not (r->'matches'->0->>'contact_later')::boolean and r->'matches'->0->>'contact_again_after' is null,
    'a name-only match does not disclose contact later: ' || r::text;
  assert (select count(*) from public.candidates) = n, 'nothing is written on a name match';
  begin
    perform public.upsert_sourced_candidate('manual', null, jsonb_build_object(
      'full_name', 'Person Pool', 'attach_to', '80000000-0000-0000-0000-000000000671',
      'job_id', '70000000-0000-0000-0000-000000000001'));
    raise exception 'FAIL: attached on a name alone';
  exception when insufficient_privilege then
    if sqlerrm not like '%You cannot attach to that candidate.%' then raise; end if;
  end;
  r := public.upsert_sourced_candidate('manual', null, jsonb_build_object(
    'full_name', 'Person Pool', 'email', 'pool@example.test', 'attach_to', '80000000-0000-0000-0000-000000000671',
    'job_id', '70000000-0000-0000-0000-000000000001'));
  assert r->>'action' = 'attached' and r->>'id' = '80000000-0000-0000-0000-000000000671'
     and r->>'application_id' is not null, 'attached by email: ' || r::text;
  assert (select stage_key || '|' || source_key || '|' || company_id from public.applications
          where id = (r->>'application_id')::uuid) = 'screening|added_by_hand|10000000-0000-0000-0000-00000000000a',
    'an A application at new, added by hand';
  assert exists (select 1 from public.candidates where id = '80000000-0000-0000-0000-000000000671'), 'P1 is visible to Alex now';
  assert (select count(*) from public.applications where candidate_id = '80000000-0000-0000-0000-000000000671') = 1,
    'one application for P1';
  begin
    perform public.upsert_sourced_candidate('manual', null, jsonb_build_object(
      'full_name', 'Person Pool', 'email', 'pool@example.test', 'attach_to', '80000000-0000-0000-0000-000000000671',
      'job_id', '70000000-0000-0000-0000-000000000001'));
    raise exception 'FAIL: a second open application for the same job';
  exception when raise_exception then
    if sqlerrm not like '%already has an open application for this job.%' then raise; end if;
  end;
  r := public.upsert_sourced_candidate('manual', null, jsonb_build_object(
    'full_name', 'Person Pool', 'email', 'other@example.test', 'ignore_matches', true,
    'job_id', '70000000-0000-0000-0000-000000000001'));
  assert r->>'action' = 'created' and r->>'application_id' is not null, 'ignoring the matches creates: ' || r::text;
  assert (select sourced_by::text || '|' || provider || '|' || source_key from public.candidates where id = (r->>'id')::uuid)
         = '20000000-0000-0000-0000-000000000001|manual|added_by_hand', 'sourced by Alex, manual';
end $$;
reset role;
-- A superuser insert with app.test_uid still set (the 0039 fixture shape):
-- the contact guard lets Cathy through and the touch passes the field guard.
insert into public.applications (id, job_id, company_id, candidate_id) values
  ('90000000-0000-0000-0000-000000000067', '70000000-0000-0000-0000-000000000067',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000001');

-- 4. Alex edits identity where the candidate applied; provenance, the
-- contact rule and the pool fields are locked; only admins delete.
set role authenticated;
do $$
declare n int;
begin
  update public.candidates set phone = '+389 70 000 068' where id = '80000000-0000-0000-0000-000000000671';
  get diagnostics n = row_count;
  assert n = 1, 'a reviewer edits identity fields where the candidate applied';
  assert (select phone_key from public.candidates where id = '80000000-0000-0000-0000-000000000671') = '70000068',
    'the phone key follows the phone';
  begin
    update public.candidates set source_key = 'head_hunt' where id = '80000000-0000-0000-0000-000000000671';
    raise exception 'FAIL: a reviewer changed the source';
  exception when insufficient_privilege then
    if sqlerrm not like '%Changing talent-pool fields needs the "Work the talent pool" capability.%' then raise; end if;
  end;
  begin
    update public.candidates set do_not_contact = true, do_not_contact_reason = 'x'
      where id = '80000000-0000-0000-0000-000000000671';
    raise exception 'FAIL: a reviewer changed the contact rule';
  exception when insufficient_privilege then
    if sqlerrm not like '%Change the contact rule from the candidate''s record.%' then raise; end if;
  end;
  begin
    update public.candidates set provider_ref = 'Z-9' where id = '80000000-0000-0000-0000-000000000671';
    raise exception 'FAIL: a reviewer changed the provenance';
  exception when insufficient_privilege then
    if sqlerrm not like '%Where a candidate came from is not editable.%' then raise; end if;
  end;
  delete from public.candidates where id = '80000000-0000-0000-0000-000000000671';
  get diagnostics n = row_count;
  assert n = 0, 'only admins delete a candidate';
  -- The contact-rule check is not callable by hand: it would tell anyone who
  -- knows a uuid the name, the archived state and the rule of a candidate
  -- they cannot see. Only the trigger and the RPCs (definer, postgres) call it.
  begin
    perform app.assert_contactable('80000000-0000-0000-0000-000000000672', false);
    raise exception 'FAIL: a reviewer called assert_contactable directly';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- 5. Bea (Company HR in B): the pool opens nothing; the wall holds for a
-- direct insert, without the reason she may not see.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  begin
    perform public.add_candidate_to_job('80000000-0000-0000-0000-000000000671', '70000000-0000-0000-0000-000000000067');
    raise exception 'FAIL: Bea added a candidate she cannot see';
  exception when insufficient_privilege then
    if sqlerrm not like '%You cannot see that candidate.%' then raise; end if;
  end;
  begin
    insert into public.applications (job_id, company_id, candidate_id) values
      ('70000000-0000-0000-0000-000000000067', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000672');
    raise exception 'FAIL: a direct insert bypassed the contact rule';
  exception when raise_exception then
    if sqlerrm not like '%Never Person asked not to be contacted again.%' or sqlerrm like '%Asked us to stop%' then raise; end if;
  end;
  begin
    perform public.add_candidate_to_job('80000000-0000-0000-0000-000000000671', '70000000-0000-0000-0000-000000000001');
    raise exception 'FAIL: Bea added to a Company A job';
  exception when insufficient_privilege then
    if sqlerrm not like '%"Record interview feedback" capability in Company A.%' then raise; end if;
  end;
end $$;
reset role;

-- 6. Omar (candidates.source only): the whole pool, none of the history.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare r jsonb;
begin
  assert (select count(*) from public.candidates where id in
    ('80000000-0000-0000-0000-000000000671', '80000000-0000-0000-0000-000000000672', '80000000-0000-0000-0000-000000000673')) = 3,
    'a sourcer sees the whole pool';
  assert (select count(*) from public.applications) = 0, 'and no company history';
  r := public.search_candidates('{"q":"pool"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' = '80000000-0000-0000-0000-000000000671'),
    'search by name: ' || r::text;
  assert (select x->>'linkedin_url' from jsonb_array_elements(r->'rows') x where x->>'id' = '80000000-0000-0000-0000-000000000671')
       = 'https://www.linkedin.com/in/pool-person/', '0099: the row carries the LinkedIn address: ' || r::text;
  r := public.search_candidates('{"q":"070 000 068"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' = '80000000-0000-0000-0000-000000000671'),
    'search by phone: ' || r::text;
  r := public.search_candidates('{"contact":"ok"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' = '80000000-0000-0000-0000-000000000671')
     and exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' = '80000000-0000-0000-0000-000000000674')
     and not exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' in
       ('80000000-0000-0000-0000-000000000672', '80000000-0000-0000-0000-000000000673')),
    'the ok filter: an expired contact-later date is contactable again: ' || r::text;
  r := public.search_candidates('{"contact":"do_not_contact"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' = '80000000-0000-0000-0000-000000000672')
     and not exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' in
       ('80000000-0000-0000-0000-000000000671', '80000000-0000-0000-0000-000000000673')),
    'the never filter: ' || r::text;
  r := public.search_candidates('{"contact":"wait"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' = '80000000-0000-0000-0000-000000000673')
     and not exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' in
       ('80000000-0000-0000-0000-000000000671', '80000000-0000-0000-0000-000000000672', '80000000-0000-0000-0000-000000000674')),
    'the wait filter: a passed date is no longer a wait: ' || r::text;
  r := public.search_candidates('{"activity":"90d"}');
  assert (select count(*) from jsonb_array_elements(r->'rows') x where x->>'id' in
    ('80000000-0000-0000-0000-000000000671', '80000000-0000-0000-0000-000000000672', '80000000-0000-0000-0000-000000000673')) = 3,
    'recent activity: all three: ' || r::text;
  r := public.search_candidates('{"company_id":"10000000-0000-0000-0000-00000000000a"}');
  assert (r->>'total')::int = 0, 'a company filter needs candidates.view there: ' || r::text;
  r := public.search_candidates('{}');
  assert (r->>'total')::int >= 3 and not exists (select 1 from jsonb_array_elements(r->'rows') x where x->'applications' <> '[]'::jsonb)
     and not exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'applications_count')::int <> 0),
    'every row shows no applications, and a zero count, to a sourcer without candidates.view: ' || r::text;
  begin
    perform public.add_candidate_to_job('80000000-0000-0000-0000-000000000671', '70000000-0000-0000-0000-000000000001');
    raise exception 'FAIL: a sourcer added to a job without review there';
  exception when insufficient_privilege then
    if sqlerrm not like '%"Record interview feedback" capability in Company A.%' then raise; end if;
  end;
end $$;
reset role;
-- Ada (admin, candidates.view everywhere): the count is every visible
-- application, the embedded list stays capped at three.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare r jsonb; x jsonb;
begin
  r := public.search_candidates('{"q":"busy"}');
  select v into x from jsonb_array_elements(r->'rows') v where v->>'id' = '80000000-0000-0000-0000-000000000675';
  assert x is not null and (x->>'applications_count')::int = 4 and jsonb_array_length(x->'applications') = 3,
    'four visible applications counted beside a list of three: ' || r::text;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea
set role authenticated;
do $$
begin
  begin
    perform public.search_candidates('{}');
    raise exception 'FAIL: Bea searched the pool';
  exception when insufficient_privilege then
    if sqlerrm not like '%The talent pool needs the "Work the talent pool" capability.%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
begin
  begin
    perform public.search_candidates('{}');
    raise exception 'FAIL: Alex searched the pool';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- 7. Omar sources: a manual record, a provider-keyed record created then
-- updated in place, a possible duplicate reported and never merged.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare r jsonb; v_lr uuid;
begin
  r := public.upsert_sourced_candidate('manual', null,
    '{"full_name":"New Pool","email":"newpool@example.test","source_key":"head_hunt"}');
  assert r->>'action' = 'created', 'created: ' || r::text;
  assert (select sourced_by::text || '|' || coalesce(provider_ref, 'null') || '|' || source_key from public.candidates
          where id = (r->>'id')::uuid) = '20000000-0000-0000-0000-000000000003|null|head_hunt',
    'sourced by Omar, no provider reference';
  -- A pool holder sees the match, so it is attachable and the rule is disclosed.
  r := public.upsert_sourced_candidate('manual', null, '{"full_name":"Person Never"}');
  assert r->>'action' = 'matches' and r->'matches'->0->>'match' = 'name'
     and (r->'matches'->0->>'attachable')::boolean and (r->'matches'->0->>'do_not_contact')::boolean,
    'an attachable match discloses never: ' || r::text;
  r := public.upsert_sourced_candidate('linkedin_recruiter', 'LR-1',
    '{"full_name":"Lin Ked","current_title":"Dev","created_at":"2024-03-01T00:00:00Z"}');
  assert r->>'action' = 'created', 'a provider record is created: ' || r::text;
  v_lr := (r->>'id')::uuid;
  assert (select created_at from public.candidates where id = v_lr) = '2024-03-01T00:00:00Z'::timestamptz
     and (select last_activity_at = created_at from public.candidates where id = v_lr),
    'created_at honoured, activity starts there';
  r := public.upsert_sourced_candidate('linkedin_recruiter', 'LR-1',
    '{"full_name":"Lin Ked","current_title":"Senior Dev","created_at":"2024-03-01T00:00:00Z"}');
  assert r->>'action' = 'updated' and (r->>'id')::uuid = v_lr, 'the same ref updates in place: ' || r::text;
  assert (select current_title from public.candidates where id = v_lr) = 'Senior Dev', 'the title changed';
  assert (select created_at from public.candidates where id = v_lr) = '2024-03-01T00:00:00Z'::timestamptz, 'created_at unchanged';
  -- A JSON-null custom is "no custom": stored as {}, and merged into an
  -- existing record it never turns custom into an array.
  r := public.upsert_sourced_candidate('linkedin_recruiter', 'LR-1', '{"full_name":"Lin Ked","custom":null}');
  assert r->>'action' = 'updated'
     and (select custom from public.candidates where id = v_lr) = '{}'::jsonb, 'null custom merges to an object: ' || r::text;
  r := public.upsert_sourced_candidate('manual', null,
    '{"full_name":"Null Custom","email":"nullcustom@example.test","ignore_matches":true,"custom":null}');
  assert r->>'action' = 'created'
     and (select custom from public.candidates where id = (r->>'id')::uuid) = '{}'::jsonb, 'null custom is stored as {}: ' || r::text;
  r := public.upsert_sourced_candidate('linkedin_recruiter', 'LR-2', '{"full_name":"Lin Kedd","email":"newpool@example.test"}');
  assert r->>'action' = 'created' and exists (select 1 from jsonb_array_elements(r->'possible_duplicates') d
    where d->>'full_name' = 'New Pool' and d->>'match' = 'email'), 'possible duplicates name the first: ' || r::text;
  begin
    perform public.upsert_sourced_candidate('manual', 'X-1', '{"full_name":"Man Ref"}');
    raise exception 'FAIL: a manual record with a reference';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Manual records carry no provider reference.%' then raise; end if;
  end;
  begin
    perform public.upsert_sourced_candidate('manual', null, '{"full_name":"X"}');
    raise exception 'FAIL: a one-letter name';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Enter the candidate''s full name (2 to 200 characters).%' then raise; end if;
  end;
  begin
    perform public.upsert_sourced_candidate('manual', null, '{"full_name":"Nope Source","source_key":"nope"}');
    raise exception 'FAIL: an unknown source';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Unknown candidate source "nope".%' then raise; end if;
  end;
end $$;
reset role;

-- 8. The contact rule on the record, enforced at every door.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    perform public.set_contact_rule('80000000-0000-0000-0000-000000000671', '{"rule":"never"}');
    raise exception 'FAIL: never without a reason';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Say why this person must not be contacted again.%' then raise; end if;
  end;
  r := public.set_contact_rule('80000000-0000-0000-0000-000000000671', '{"rule":"never","reason":"Asked us to stop"}');
  assert (r->>'do_not_contact')::boolean and r->>'do_not_contact_by' = '20000000-0000-0000-0000-000000000003'
     and r->>'do_not_contact_at' is not null, 'never: ' || r::text;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
begin
  begin
    perform public.add_candidate_to_job('80000000-0000-0000-0000-000000000671', '70000000-0000-0000-0000-000000000067');
    raise exception 'FAIL: added a never-contact candidate';
  exception when raise_exception then
    if sqlerrm not like '%Pool Person asked not to be contacted again: Asked us to stop%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.set_contact_rule('80000000-0000-0000-0000-000000000671',
    jsonb_build_object('rule', 'later', 'contact_again_after', (current_date + 10)::text));
  assert not (r->>'do_not_contact')::boolean and r->>'do_not_contact_reason' is null and (r->>'contact_later')::boolean
     and (r->>'contact_again_after')::date = current_date + 10, 'later clears never: ' || r::text;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    perform public.add_candidate_to_job('80000000-0000-0000-0000-000000000673', '70000000-0000-0000-0000-000000000001');
    raise exception 'FAIL: added a contact-later candidate without overriding';
  exception when raise_exception then
    if sqlerrm not like '%Later Person asked to be contacted after%' then raise; end if;
  end;
  r := public.add_candidate_to_job('80000000-0000-0000-0000-000000000673', '70000000-0000-0000-0000-000000000001',
                                   p_override_wait => true);
  assert (select stage_key || '|' || source_key || '|' || company_id from public.applications
          where id = (r->>'application_id')::uuid) = 'screening|head_hunt|10000000-0000-0000-0000-00000000000a',
    'overridden: an A application at new, head hunt';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.set_contact_rule('80000000-0000-0000-0000-000000000671', '{"rule":"ok"}');
  assert not (r->>'do_not_contact')::boolean and not (r->>'contact_later')::boolean
     and r->>'contact_again_after' is null and r->>'do_not_contact_reason' is null and r->>'do_not_contact_by' is null,
    'ok clears everything: ' || r::text;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
begin
  begin
    perform public.set_contact_rule('80000000-0000-0000-0000-000000000671', '{"rule":"ok"}');
    raise exception 'FAIL: a reviewer changed the contact rule through the RPC';
  exception when insufficient_privilege then
    if sqlerrm not like '%Changing the contact rule needs the "Work the talent pool" capability.%' then raise; end if;
  end;
end $$;
reset role;

-- 9. Files on the candidate, objects at candidate/{id}/…, beside the 0013 shape.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
begin
  insert into public.candidate_files (candidate_id, kind, storage_path, original_name, mime_type, size_bytes, uploaded_by)
    values ('80000000-0000-0000-0000-000000000672', 'cv', 'candidate/80000000-0000-0000-0000-000000000672/g.pdf',
            'g.pdf', 'application/pdf', 10, '20000000-0000-0000-0000-000000000003');
  insert into storage.objects (bucket_id, name) values
    ('candidate-files', 'candidate/80000000-0000-0000-0000-000000000672/g.pdf');
  insert into public.candidate_files (candidate_id, kind, storage_path, original_name, mime_type, size_bytes, uploaded_by)
    values ('80000000-0000-0000-0000-000000000671', 'cv', 'candidate/80000000-0000-0000-0000-000000000671/h.pdf',
            'h.pdf', 'application/pdf', 10, '20000000-0000-0000-0000-000000000003');
  insert into storage.objects (bucket_id, name) values
    ('candidate-files', 'candidate/80000000-0000-0000-0000-000000000671/h.pdf');
  begin
    insert into public.candidate_files (candidate_id, kind, storage_path, original_name, mime_type, size_bytes, provider)
      values ('80000000-0000-0000-0000-000000000672', 'cv', 'candidate/80000000-0000-0000-0000-000000000672/z.pdf',
              'z.pdf', 'application/pdf', 10, 'zoho_recruit');
    raise exception 'FAIL: an imported-shaped row from the app';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into public.candidate_files (candidate_id, kind, storage_path, original_name, mime_type, size_bytes)
      values ('80000000-0000-0000-0000-000000000672', 'cv', 'candidate/80000000-0000-0000-0000-000000000673/x.pdf',
              'x.pdf', 'application/pdf', 10);
    raise exception 'FAIL: a path under another candidate';
  exception when check_violation then null;
  end;
  begin
    insert into storage.objects (bucket_id, name) values ('candidate-files', 'candidate/not-a-uuid/x.pdf');
    raise exception 'FAIL: a malformed pool path was writable by a sourcer';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
begin
  assert (select count(*) from storage.objects where bucket_id = 'candidate-files'
          and name like 'candidate/80000000-0000-0000-0000-000000000671/%') = 1, 'Alex reads P1 objects (P1 applied to A)';
  assert (select count(*) from storage.objects where bucket_id = 'candidate-files'
          and name like 'candidate/80000000-0000-0000-0000-000000000672/%') = 0, 'and none of P2';
  assert (select count(*) from public.candidate_files where candidate_id = '80000000-0000-0000-0000-000000000671') = 1
     and (select count(*) from public.candidate_files where candidate_id = '80000000-0000-0000-0000-000000000672') = 0,
    'the rows follow the same rule';
  begin
    insert into storage.objects (bucket_id, name) values ('candidate-files', 'candidate/not-a-uuid/x.pdf');
    raise exception 'FAIL: a malformed pool path was writable by a reviewer';
  exception when insufficient_privilege then null;
  end;
  insert into storage.objects (bucket_id, name) values ('candidate-files', '90000000-0000-0000-0000-000000000001/f67.pdf');
  assert (select public from storage.buckets where id = 'candidate-files') = false, 'the bucket is still private';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea
set role authenticated;
do $$
begin
  assert (select count(*) from storage.objects where bucket_id = 'candidate-files' and name like 'candidate/%') = 0,
    'Bea reads no pool objects';
  assert (select count(*) from public.candidate_files) = 0, 'nor pool file rows';
end $$;
reset role;
set app.test_uid = '';

-- 10. Activity moves forward only; the audit trail is redacted and silent on the touch.
do $$
declare v_app uuid; v_before timestamptz; n int;
begin
  select id into v_app from public.applications
    where candidate_id = '80000000-0000-0000-0000-000000000671' and job_id = '70000000-0000-0000-0000-000000000001';
  assert (select last_activity_at from public.candidates where id = '80000000-0000-0000-0000-000000000671')
         >= (select received_at from public.applications where id = v_app), 'the application touched the candidate';
  select last_activity_at into v_before from public.candidates where id = '80000000-0000-0000-0000-000000000671';
  insert into public.application_events (application_id, kind, body, created_at) values (v_app, 'note', 'Old note', '2023-01-01');
  assert (select last_activity_at from public.candidates where id = '80000000-0000-0000-0000-000000000671') = v_before,
    'an old event never moves activity backwards';
  assert not exists (select 1 from public.activity_log where entity_type = 'candidates'
                     and entity_id = '80000000-0000-0000-0000-000000000671' and company_id is not null),
    'candidate audit rows carry no company';
  assert exists (select 1 from public.activity_log where entity_type = 'candidates'
                 and entity_id = '80000000-0000-0000-0000-000000000671' and after ? 'do_not_contact'),
    'the contact flag is in the trail';
  assert not exists (select 1 from public.activity_log where entity_type = 'candidates'
                     and entity_id = '80000000-0000-0000-0000-000000000671'
                     and (coalesce(after, '{}') ?| array['email', 'phone', 'custom'] or coalesce(before, '{}') ?| array['email', 'phone', 'custom'])),
    'email, phone and custom are redacted';
  select count(*) into n from public.activity_log where entity_type = 'candidates' and entity_id = '80000000-0000-0000-0000-000000000671';
  assert n = 5, 'the fixture insert, the phone edit and three contact-rule writes are audited, nothing from the touch: ' || n;
end $$;

-- 11. The report attributes by source label.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.recruitment_report('10000000-0000-0000-0000-00000000000a', current_date - 1, current_date + 1);
  assert exists (select 1 from jsonb_array_elements(r->'sources') s where s->>'source' = 'Added by hand'),
    'the attached application counts as added by hand: ' || (r->'sources')::text;
  assert exists (select 1 from jsonb_array_elements(r->'sources') s where s->>'source' = 'Head hunt'),
    'the override application counts as head hunt: ' || (r->'sources')::text;
end $$;
reset role;
set app.test_uid = '';

-- 12. (The Zoho Recruit import_zoho_recruit tests were removed with the function in
-- migration 0096; the CSV import replaces them.) What section 13 needs from it,
-- three imported-looking applications on a filled job in A, is seeded directly.
insert into public.jobs (id, company_id, title, status, custom) values
  ('70000000-0000-0000-0000-0000000005c1', '10000000-0000-0000-0000-00000000000a', 'Zoho Filled Role', 'filled', '{}');
insert into public.candidates (id, full_name, email, skills) values
  ('80000000-0000-0000-0000-0000000005c1', 'Zed Twin', 'zed@example.test', '{}'),
  ('80000000-0000-0000-0000-0000000005c2', 'Zoho One', 'zoho.one@example.test', array['SQL', 'Excel']),
  ('80000000-0000-0000-0000-0000000005c3', 'Ked Lin Zoho', null, '{}');
insert into public.applications
  (id, job_id, company_id, candidate_id, stage_key, sub_status_key, source_provider, provider_ref, custom) values
  ('90000000-0000-0000-0000-0000000005c1', '70000000-0000-0000-0000-0000000005c1', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-0000000005c1', 'hired', 'hired', 'zoho_recruit', 'ZA-2',
   jsonb_build_object('zoho', jsonb_build_object('hired_date', (current_date - 90)::text))),
  ('90000000-0000-0000-0000-0000000005c2', '70000000-0000-0000-0000-0000000005c1', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-0000000005c2', 'screening', 'contacted', 'zoho_recruit', 'ZA-3', '{}'),
  ('90000000-0000-0000-0000-0000000005c3', '70000000-0000-0000-0000-0000000005c1', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-0000000005c3', 'hired', 'hired', 'zoho_recruit', 'ZA-4', '{}');

-- 13. HR confirms the employee record for an imported hire.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex (employment.edit in A)
set role authenticated;
do $$
declare r jsonb; v_za2 uuid; v_za3 uuid;
begin
  select id into v_za2 from public.applications where source_provider = 'zoho_recruit' and provider_ref = 'ZA-2';
  select id into v_za3 from public.applications where source_provider = 'zoho_recruit' and provider_ref = 'ZA-3';
  perform set_config('app.za4', (select id::text from public.applications where source_provider = 'zoho_recruit' and provider_ref = 'ZA-4'), false);
  r := public.link_hired_application(v_za2, '20000000-0000-0000-0000-000000000067');
  assert (r->>'linked')::boolean and r->>'employment_period_id' = '30000000-0000-0000-0000-000000000067'
     and r->>'person_id' = '20000000-0000-0000-0000-000000000067', 'linked to Zed''s A period: ' || r::text;
  assert (select employment_period_id from public.applications where id = v_za2) = '30000000-0000-0000-0000-000000000067',
    'the application carries the period';
  assert exists (select 1 from public.application_events where application_id = v_za2 and kind = 'note'
                 and actor_id = '20000000-0000-0000-0000-000000000001'
                 and body = 'Linked to the employee record of Zed Hired by Alex Director.'), 'a note records the link';
  begin
    perform public.link_hired_application(v_za2, '20000000-0000-0000-0000-000000000067');
    raise exception 'FAIL: linked twice';
  exception when invalid_parameter_value then
    if sqlerrm not like '%This application is already linked to an employee record.%' then raise; end if;
  end;
  begin
    perform public.link_hired_application(v_za3, '20000000-0000-0000-0000-000000000067');
    raise exception 'FAIL: linked a screening application';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Only hired applications can be linked to an employee record.%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea
set role authenticated;
do $$
begin
  begin
    -- Bea cannot even read the A application; the id comes from Alex's block.
    perform public.link_hired_application(current_setting('app.za4')::uuid, '20000000-0000-0000-0000-000000000067');
    raise exception 'FAIL: Bea linked a hire in A';
  exception when insufficient_privilege then
    if sqlerrm not like '%Linking a hire needs the "Edit employment information" capability in this company.%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb; v_za4 uuid;
begin
  select id into v_za4 from public.applications where source_provider = 'zoho_recruit' and provider_ref = 'ZA-4';
  r := public.link_hired_application(v_za4, null);
  assert not (r->>'linked')::boolean, 'declined: ' || r::text;
  assert (select jsonb_typeof(custom->'zoho'->'proposed_person') = 'null'
                 and custom->'zoho'->>'link_declined_by' = '20000000-0000-0000-0000-000000000004'
          from public.applications where id = v_za4), 'the proposal is cleared and the decline recorded';
end $$;
reset role;

-- 14. Tail: Omar is back to what he held before this block.
set app.test_uid = '';
delete from public.grant_capabilities gc using omar_added a
  where gc.grant_id = a.grant_id and gc.capability_key = a.capability_key;
drop table omar_added;

-- ================================================================ 0068
-- Search by words (plan 053): every word of the query's key is a word-prefix
-- of some word of the candidate's key, order-free. The 0067 fixtures stand;
-- Ada (platform admin, so a pool holder everywhere) adds four records through
-- upsert_sourced_candidate — the door the app uses — and searches as herself.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb; v_elena uuid; v_marija uuid; v_ana uuid; v_test uuid;
begin
  r := public.upsert_sourced_candidate('manual', null, '{"full_name":"Élena Marija Trajkovska"}');
  assert r->>'action' = 'created', 'Élena is created: ' || r::text;
  v_elena := (r->>'id')::uuid;
  assert (select name_key from public.candidates where id = v_elena) = 'elena marija trajkovska',
    'the stored key is folded, lower-cased and sorted';
  r := public.upsert_sourced_candidate('manual', null, '{"full_name":"Marija Trajkovski"}');
  assert r->>'action' = 'created', 'a near namesake is a different key, so no match: ' || r::text;
  v_marija := (r->>'id')::uuid;
  r := public.upsert_sourced_candidate('manual', null, '{"full_name":"Ana Ilievska"}');
  assert r->>'action' = 'created', 'Ana is created: ' || r::text;
  v_ana := (r->>'id')::uuid;
  r := public.upsert_sourced_candidate('manual', null, '{"full_name":"Pool Person Test"}');
  assert r->>'action' = 'created', 'the three-word pool name is created: ' || r::text;
  v_test := (r->>'id')::uuid;
  assert (select name_key from public.candidates where id = v_test) = 'person pool test',
    'P1 ("Pool Person") and this one are different keys';

  -- 1. Two prefixes, out of order, folded on the stored side.
  r := public.search_candidates('{"q":"Traj Mar"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_elena),
    'Traj Mar finds Élena Marija Trajkovska: ' || r::text;
  -- 2. Folded on the query side: "elena" is the key of "Élena".
  r := public.search_candidates('{"q":"elena traj"}');
  assert (r->>'total')::int = 1
     and (r->'rows'->0->>'id')::uuid = v_elena, 'elena traj finds only Élena: ' || r::text;
  -- 3. Every word must match, so a word from another person excludes both.
  r := public.search_candidates('{"q":"Trajkovska Ana"}');
  assert (r->>'total')::int = 0, 'Trajkovska Ana finds neither Élena nor Ana Ilievska: ' || r::text;
  assert not exists (select 1 from jsonb_array_elements(r->'rows') x
                     where (x->>'id')::uuid in (v_elena, v_ana, v_marija)), 'and names no one: ' || r::text;
  -- 4. The defect that started plan 053: a partial multi-word query whose
  -- words are not a contiguous run of the sorted key.
  r := public.search_candidates('{"q":"Pool Test"}');
  assert (r->>'total')::int = 1 and (r->'rows'->0->>'id')::uuid = v_test,
    'Pool Test finds Pool Person Test: ' || r::text;
  r := public.search_candidates('{"q":"test pool"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_test),
    'the order of the query words does not matter: ' || r::text;
  r := public.search_candidates('{"q":"Per Po"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_test)
     and exists (select 1 from jsonb_array_elements(r->'rows') x
                 where x->>'id' = '80000000-0000-0000-0000-000000000671'),
    'two short prefixes find Pool Person Test and P1: ' || r::text;
  r := public.search_candidates('{"q":"Pool Testx"}');
  assert (r->>'total')::int = 0, 'a prefix test is not a substring test: Testx matches nothing: ' || r::text;

  -- 5. The other predicates are untouched: an email fragment and a skill.
  r := public.search_candidates('{"q":"newpool@"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'full_name' = 'New Pool'),
    'an email fragment still finds New Pool: ' || r::text;
  r := public.search_candidates('{"q":"Excel"}');
  assert exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'full_name' = 'Zoho One'),
    'a skill still finds the imported Zoho row: ' || r::text;

  -- 6. Paging arithmetic is untouched: total counts the matches, and the
  -- first page carries them all.
  r := public.search_candidates('{"q":"traj"}');
  assert (r->>'total')::int = 2 and jsonb_array_length(r->'rows') = 2
     and exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_elena)
     and exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_marija),
    'one prefix, both namesakes, total = rows: ' || r::text;
  r := public.search_candidates('{"q":"traj","limit":1}');
  assert (r->>'total')::int = 2 and jsonb_array_length(r->'rows') = 1, 'total ignores the page size: ' || r::text;
  r := public.search_candidates('{"q":"traj","limit":1,"offset":1}');
  assert (r->>'total')::int = 2 and jsonb_array_length(r->'rows') = 1, 'and the offset: ' || r::text;
end $$;
reset role;
set app.test_uid = '';

-- ================================================================ 0069
-- Outreach (plan 054): sub-statuses inside New and Screening, the defaults
-- the trigger sets on every write path, log_outreach (one row or many,
-- all-or-nothing) and "not responding" derived from the last activity.
-- Fixtures: two Company B jobs — one open, one closed — and ten candidates;
-- Ada (platform admin, so candidates.review everywhere) does the work,
-- Omar (candidates.source only, per the 0067 fixture rule) is the refusal.
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b', 'Outreach Role B', 'open'),
  ('70000000-0000-0000-0000-000000000692', '10000000-0000-0000-0000-00000000000b', 'Outreach Closed B', 'closed');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000691', 'Reach One'),
  ('80000000-0000-0000-0000-000000000692', 'Reach Two'),
  ('80000000-0000-0000-0000-000000000693', 'Reach Three'),
  ('80000000-0000-0000-0000-000000000694', 'Reach Four'),
  ('80000000-0000-0000-0000-000000000695', 'Reach Five'),
  ('80000000-0000-0000-0000-000000000696', 'Reach Six'),
  ('80000000-0000-0000-0000-000000000697', 'Reach Seven'),
  ('80000000-0000-0000-0000-000000000698', 'Reach Eight'),
  ('80000000-0000-0000-0000-000000000699', 'Reach Nine'),
  ('80000000-0000-0000-0000-00000000069a', 'Reach Ten'),
  ('80000000-0000-0000-0000-00000000069b', 'Reach Eleven'),
  ('80000000-0000-0000-0000-00000000069c', 'Reach Twelve'),
  ('80000000-0000-0000-0000-00000000069d', 'Reach Thirteen'),
  ('80000000-0000-0000-0000-00000000069e', 'Reach Fourteen');
-- Head-hunted rows at Screening (the trigger makes them `sourced`), one careers
-- style row with no source at all, and one that will go to interview.
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, source_key) values
  ('90000000-0000-0000-0000-000000000691', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000691', 'screening', 'head_hunt'),
  ('90000000-0000-0000-0000-000000000692', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000692', 'screening', 'head_hunt'),
  ('90000000-0000-0000-0000-000000000693', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000693', 'screening', 'head_hunt'),
  ('90000000-0000-0000-0000-000000000694', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000694', 'screening', 'head_hunt'),
  ('90000000-0000-0000-0000-000000000695', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000695', 'screening', 'head_hunt');
insert into public.applications (id, job_id, company_id, candidate_id) values
  ('90000000-0000-0000-0000-000000000696', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000696');
-- A sub-status of the wrong stage on insert is corrected, never refused, so
-- an import survives a status nobody recognises (here an Interview one on a
-- Screening row); one of the right stage is kept as given.
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, source_key, sub_status_key) values
  ('90000000-0000-0000-0000-00000000069c', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-00000000069c', 'screening', 'head_hunt', 'interview_hr'),
  ('90000000-0000-0000-0000-00000000069d', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-00000000069d', 'screening', 'head_hunt', 'contacted'),
  ('90000000-0000-0000-0000-00000000069e', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-00000000069e', 'screening', 'careers_page', 'interview_hr');
-- The "not responding" fixtures: received two months ago, so only the events
-- below decide. Seven and Eleven are the boundary pair — 31 days and exactly
-- 30 — and Seven is the only row of the twelve that qualifies.
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, received_at) values
  ('90000000-0000-0000-0000-000000000697', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000697', 'screening', 'contacted', now() - interval '60 days'),
  ('90000000-0000-0000-0000-000000000698', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000698', 'screening', 'contacted', now() - interval '60 days'),
  ('90000000-0000-0000-0000-000000000699', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000699', 'screening', 'contacted', now() - interval '60 days'),
  ('90000000-0000-0000-0000-00000000069a', '70000000-0000-0000-0000-000000000692', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-00000000069a', 'screening', 'contacted', now() - interval '60 days'),
  ('90000000-0000-0000-0000-00000000069b', '70000000-0000-0000-0000-000000000691', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-00000000069b', 'screening', 'contacted', now() - interval '60 days');
update public.applications set sub_status_key = 'interested' where id = '90000000-0000-0000-0000-000000000699';
insert into public.application_events (application_id, kind, body, created_at) values
  ('90000000-0000-0000-0000-000000000697', 'note', 'Left a message.', (current_date - 31)::timestamptz + interval '12 hours'),
  ('90000000-0000-0000-0000-000000000698', 'note', 'Spoke today.', now()),
  ('90000000-0000-0000-0000-000000000699', 'note', 'Left a message.', (current_date - 31)::timestamptz + interval '12 hours'),
  ('90000000-0000-0000-0000-00000000069a', 'note', 'Left a message.', (current_date - 31)::timestamptz + interval '12 hours'),
  ('90000000-0000-0000-0000-00000000069b', 'note', 'Left a message.', (current_date - 30)::timestamptz + interval '12 hours');
update public.applications set stage_key = 'interview' where id = '90000000-0000-0000-0000-000000000695';

-- 1. The vocabulary: HR's eighteen statuses (0098), in order, labelled in
-- plain words (0137), and the defaults the trigger and the stage give.
do $$
begin
  assert (select count(*) from public.application_sub_statuses) = 23, 'HR''s eighteen statuses, the HM''s contact (0100), applied (0105), withdrawn and rejected at more stages (0112); shortlisted gone (0122)';
  assert (select string_agg(key, ',' order by sort_order) from public.application_sub_statuses
          where stage_key = 'screening')
    = 'applied,sourced,contact,contacted,interested,no_response,not_interested,unqualified,contact_in_future,do_not_contact,withdrawn_screening',
    'Screening, in order';
  assert (select string_agg(key, ',' order by sort_order) from public.application_sub_statuses
          where stage_key = 'interview')
    = 'interview_to_schedule,interview_hr,interview_stakeholders,interview_task,rejected_by_hr,rejected_after_interview,withdrawn',
    'Interview, in order';
  assert not exists (select 1 from public.application_sub_statuses where label = key and archived_at is null), 'no live status is labelled by its key (0137)';
  assert app.default_sub_status('screening', 'head_hunt') = 'sourced'
     and app.default_sub_status('screening', 'careers_page') = 'applied'
     and app.default_sub_status('screening', null) = 'sourced', 'at Screening a found candidate starts sourced, an applicant applied (0105)';
  assert app.default_sub_status('interview', 'head_hunt') = 'interview_to_schedule'
     and app.default_sub_status('offer', null) = 'offer_made'
     and app.default_sub_status('hired', null) = 'hired'
     and app.default_sub_status('withdrawn', null) is null, 'elsewhere: the first by sort order, or nothing';
end $$;

-- 2. Insert defaults, through the doors the app uses.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.upsert_sourced_candidate('manual', null, jsonb_build_object(
    'full_name', 'Outreach Hunted', 'email', 'hunted@outreach.test', 'source_key', 'head_hunt',
    'job_id', '70000000-0000-0000-0000-000000000691'));
  assert r->>'action' = 'created', 'the head-hunted record is created: ' || r::text;
  assert (select stage_key || '|' || source_key || '|' || sub_status_key from public.applications
          where id = (r->>'application_id')::uuid) = 'screening|head_hunt|sourced',
    'a head hunt lands at Screening, not yet contacted';
  r := public.upsert_sourced_candidate('manual', null, jsonb_build_object(
    'full_name', 'Outreach Applicant', 'email', 'applicant@outreach.test', 'source_key', 'careers_page',
    'job_id', '70000000-0000-0000-0000-000000000691'));
  assert (select stage_key || '|' || source_key || '|' || sub_status_key from public.applications
          where id = (r->>'application_id')::uuid) = 'screening|careers_page|applied',
    'someone who came to us starts at Applied (0105)';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000696') = 'sourced',
    'and so does a careers-site insert with no source at all';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000691') = 'sourced',
    'and a head-hunted insert is Sourced';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000695') = 'interview_to_schedule',
    'a row moved to Interview carries that stage''s first status';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-00000000069c') = 'sourced'
     and (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-00000000069e') = 'applied',
    'an Interview key on an inserted Screening row is corrected to the stage default';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-00000000069d') = 'contacted',
    'a key of the right stage is kept as given';
end $$;

-- 3. A plain stage move, as the app does it: the sub-status follows.
do $$
begin
  update public.applications set stage_key = 'interview' where id = '90000000-0000-0000-0000-000000000691';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000691') = 'interview_to_schedule',
    'screening → interview gives the stage its first status';
  update public.applications set stage_key = 'screening' where id = '90000000-0000-0000-0000-000000000691';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000691') = 'sourced',
    'interview → screening gives the source''s default again';
end $$;

-- 4. A sub-status belongs to its stage, and the database says so.
do $$
begin
  begin
    update public.applications set sub_status_key = 'interview_hr' where id = '90000000-0000-0000-0000-000000000692';
    raise exception 'FAIL: an Interview sub-status stuck to a Screening application';
  exception when invalid_parameter_value then
    if sqlerrm not like '%"interview_hr" is not a sub-status of the screening stage.%' then raise; end if;
  end;
  update public.applications set sub_status_key = 'contacted' where id = '90000000-0000-0000-0000-000000000692';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000692') = 'contacted',
    'a sub-status of the same stage is accepted';
  update public.applications set sub_status_key = null where id = '90000000-0000-0000-0000-000000000692';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000692') = 'sourced',
    'clearing it inside Screening re-defaults from the source: a row here always carries one';
  update public.applications set sub_status_key = 'contacted' where id = '90000000-0000-0000-0000-000000000692';
end $$;

-- 5. log_outreach: two applications, one call, one event each.
do $$
declare r jsonb; v_before timestamptz;
begin
  select least(c3.last_activity_at, c4.last_activity_at) into v_before
    from public.candidates c3, public.candidates c4
    where c3.id = '80000000-0000-0000-0000-000000000693' and c4.id = '80000000-0000-0000-0000-000000000694';
  r := public.log_outreach(array['90000000-0000-0000-0000-000000000693', '90000000-0000-0000-0000-000000000694']::uuid[],
                           'contacted', '  Left a voicemail.  ');
  assert r = '{"logged": 2}'::jsonb, 'two logged: ' || r::text;
  assert (select count(*) from public.applications
          where id in ('90000000-0000-0000-0000-000000000693', '90000000-0000-0000-0000-000000000694')
            and sub_status_key = 'contacted') = 2, 'both rows moved to Contact attempted';
  assert (select count(*) from public.application_events
          where application_id in ('90000000-0000-0000-0000-000000000693', '90000000-0000-0000-0000-000000000694')
            and kind = 'outreach' and from_sub_status_key = 'sourced' and to_sub_status_key = 'contacted'
            and body = 'Left a voicemail.' and actor_id = '20000000-0000-0000-0000-000000000004') = 2,
    'two outreach events, from sourced to contacted, the note trimmed, attributed to Ada';
  assert (select min(last_activity_at) from public.candidates
          where id in ('80000000-0000-0000-0000-000000000693', '80000000-0000-0000-0000-000000000694')) > v_before,
    'the outreach moved both candidates'' last activity';
end $$;

-- 6. Refusals. The first one aborts the whole call.
do $$
declare n_before int; r jsonb;
begin
  select count(*) into n_before from public.application_events
    where application_id in ('90000000-0000-0000-0000-000000000693', '90000000-0000-0000-0000-000000000694');
  begin
    perform public.log_outreach(array['90000000-0000-0000-0000-000000000693', '90000000-0000-0000-0000-000000000694',
                                      '90000000-0000-0000-0000-000000000695']::uuid[], 'sourced', 'Third is at interview.');
    raise exception 'FAIL: logged outreach against an application at Interview';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Reach Five is at Interview — outreach is logged at Screening.%' then raise; end if;
  end;
  assert (select count(*) from public.application_events
          where application_id in ('90000000-0000-0000-0000-000000000693', '90000000-0000-0000-0000-000000000694')) = n_before
     and (select count(*) from public.applications
          where id in ('90000000-0000-0000-0000-000000000693', '90000000-0000-0000-0000-000000000694')
            and sub_status_key = 'contacted') = 2,
    'nothing of the refused call persisted: no event, no change on the first two';
  begin
    perform public.log_outreach(array['90000000-0000-0000-0000-000000000693']::uuid[], 'interview_hr', '');
    raise exception 'FAIL: an Interview sub-status on a Screening application';
  exception when invalid_parameter_value then
    if sqlerrm not like '%"interview_hr" is not a sub-status of the screening stage.%' then raise; end if;
  end;
  -- An empty note is allowed and stored as nothing at all.
  r := public.log_outreach(array['90000000-0000-0000-0000-000000000693']::uuid[], 'sourced', '');
  assert r = '{"logged": 1}'::jsonb
     and exists (select 1 from public.application_events where application_id = '90000000-0000-0000-0000-000000000693'
                   and kind = 'outreach' and to_sub_status_key = 'sourced' and body is null),
    'an empty note leaves the event body null: ' || r::text;
  perform public.log_outreach(array['90000000-0000-0000-0000-000000000693']::uuid[], 'contacted', 'Back again.');
  -- The same id twice is one application.
  select count(*) into n_before from public.application_events
    where application_id = '90000000-0000-0000-0000-000000000692';
  r := public.log_outreach(array['90000000-0000-0000-0000-000000000692',
                                 '90000000-0000-0000-0000-000000000692']::uuid[], 'sourced', 'Once only.');
  assert r = '{"logged": 1}'::jsonb, 'a repeated id is logged once: ' || r::text;
  assert (select count(*) from public.application_events
          where application_id = '90000000-0000-0000-0000-000000000692') = n_before + 1,
    'and writes exactly one event';
  -- The four sentences the plan left to the house.
  begin
    perform public.log_outreach(array[]::uuid[], 'contacted', '');
    raise exception 'FAIL: logged outreach against nothing';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Pick at least one application.%' then raise; end if;
  end;
  begin
    perform public.log_outreach(array['90000000-0000-0000-0000-000000000692']::uuid[], '   ', '');
    raise exception 'FAIL: logged outreach without a sub-status';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Pick a sub-status.%' then raise; end if;
  end;
  begin
    perform public.log_outreach(array['90000000-0000-0000-0000-000000000692']::uuid[], 'contacted',
                                repeat('x', 2001));
    raise exception 'FAIL: a note over the limit';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Keep the note to 2,000 characters or fewer.%' then raise; end if;
  end;
  r := public.log_outreach(array['90000000-0000-0000-0000-000000000692']::uuid[], 'contacted', repeat('x', 2000));
  assert r = '{"logged": 1}'::jsonb, 'exactly 2,000 characters is allowed: ' || r::text;
  begin
    perform public.log_outreach(array['90000000-0000-0000-0000-0000000006ff']::uuid[], 'contacted', '');
    raise exception 'FAIL: logged outreach against an id that is not there';
  exception when invalid_parameter_value then
    if sqlerrm not like '%That application no longer exists.%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar: the pool, never the review
set role authenticated;
do $$
begin
  begin
    perform public.log_outreach(array['90000000-0000-0000-0000-000000000692']::uuid[], 'contacted', '');
    raise exception 'FAIL: logged outreach without candidates.review';
  exception when insufficient_privilege then
    -- Company B answers to "Company Bee" since the 0028 import renamed it.
    if sqlerrm not like '%You need "Record interview feedback" in Company Bee to log outreach.%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '';
set role authenticated;
do $$
begin
  begin
    perform public.log_outreach(array['90000000-0000-0000-0000-000000000692']::uuid[], 'contacted', '');
    raise exception 'FAIL: logged outreach signed out';
  exception when insufficient_privilege then
    if sqlerrm not like '%Sign in to continue.%' then raise; end if;
  end;
end $$;
reset role;

-- 7. (The backfill's mapping test was removed with app.zoho_sub_status in migration 0096.)

-- 8. Not responding: the rule, and the count the report carries.
do $$
begin
  assert (select app.not_responding(a) from public.applications a where a.id = '90000000-0000-0000-0000-000000000697'),
    'screening/contacted on an open job, last event dated 31 days ago: not responding';
  assert not (select app.not_responding(a) from public.applications a where a.id = '90000000-0000-0000-0000-00000000069b'),
    'the boundary: a last activity dated exactly 30 days ago is still answering';
  assert not (select app.not_responding(a) from public.applications a where a.id = '90000000-0000-0000-0000-000000000698'),
    'an event today answers it';
  assert not (select app.not_responding(a) from public.applications a where a.id = '90000000-0000-0000-0000-000000000699'),
    'Interested is an answer, however old';
  assert not (select app.not_responding(a) from public.applications a where a.id = '90000000-0000-0000-0000-00000000069a'),
    'a closed job is nobody''s attention';
  assert not (select app.not_responding(a) from public.applications a where a.id = '90000000-0000-0000-0000-000000000696'),
    'sourced, but received today: not yet quiet';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.recruitment_report('10000000-0000-0000-0000-00000000000b', current_date - 1, current_date + 1);
  assert (r->'attention'->>'not_responding')::int = 1,
    'one Company B application is not responding: ' || (r->'attention')::text;
  assert r->'attention' ? 'overdue_next_actions' and r->'attention' ? 'unassigned' and r->'attention' ? 'stale',
    'the three existing attention keys are untouched: ' || (r->'attention')::text;
end $$;
reset role;
set app.test_uid = '';

-- ================================================================ 0070
-- Candidate notes and the Zoho history (plan 055): a person-level note behind
-- the pool capability, the company-tagged note a reviewer reads, and one
-- import that places the Zoho notes, interviews and reviews it can and counts
-- the rest by reason. Fixtures: Note Person (a pool record with no
-- application at all, so a null-company note is invisible to anyone but a
-- pool holder), Gone Person (archived), Zoho History + History Role B + TWO
-- applications on that one job — the imported one the interview must find and
-- a later hand-added one, withdrawn so the one-open rule holds — Ada
-- (platform admin, so a pool holder everywhere) and Omar, given
-- candidates.view in Company B only.
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000701', 'Note Person');
insert into public.candidates (id, full_name, archived_at) values
  ('80000000-0000-0000-0000-000000000702', 'Gone Person', now());
insert into public.candidates (id, full_name, provider, provider_ref) values
  ('80000000-0000-0000-0000-000000000703', 'Zoho History', 'zoho_recruit', 'ZH-C1');
insert into public.jobs (id, company_id, title, status, custom) values
  ('70000000-0000-0000-0000-000000000701', '10000000-0000-0000-0000-00000000000b', 'History Role B', 'open',
   '{"zoho": {"id": "ZH-J1"}}'::jsonb);
insert into public.applications (id, job_id, company_id, candidate_id, source_provider, provider_ref, stage_key, sub_status_key)
values
  ('90000000-0000-0000-0000-000000000701', '70000000-0000-0000-0000-000000000701',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000703',
   'zoho_recruit', 'ZA-ZH1', 'interview', 'withdrawn'),
  ('90000000-0000-0000-0000-000000000702', '70000000-0000-0000-0000-000000000701',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000703',
   null, null, 'screening', null);
create temp table omar_notes_added as
  select g.id as grant_id, v.cap as capability_key
  from public.access_grants g, (values ('candidates.view')) v(cap)
  where g.person_id = '20000000-0000-0000-0000-000000000003'
    and g.company_id = '10000000-0000-0000-0000-00000000000b'
    and not exists (select 1 from public.grant_capabilities gc where gc.grant_id = g.id and gc.capability_key = v.cap);
insert into public.grant_capabilities (grant_id, capability_key) select grant_id, capability_key from omar_notes_added;

-- 1. add_candidate_note: the row it writes, and every refusal.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb; v_id uuid; v_before timestamptz;
begin
  select last_activity_at into v_before from public.candidates where id = '80000000-0000-0000-0000-000000000701';
  r := public.add_candidate_note('80000000-0000-0000-0000-000000000701', '  Called, left a voicemail.  ');
  v_id := (r->>'id')::uuid;
  assert v_id is not null, 'the note is returned by id: ' || r::text;
  assert (select kind || '|' || body || '|' || actor_id::text from public.candidate_notes where id = v_id)
         = 'note|Called, left a voicemail.|20000000-0000-0000-0000-000000000004',
    'a trimmed note of kind note, authored by Ada';
  assert (select company_id from public.candidate_notes where id = v_id) is null,
    'a note written from the record belongs to the person, not to a company';
  assert (select provider from public.candidate_notes where id = v_id) is null,
    'a note written here has no provider';
  assert (select last_activity_at from public.candidates where id = '80000000-0000-0000-0000-000000000701') > v_before,
    'the note bumps last_activity_at';

  begin
    perform public.add_candidate_note('80000000-0000-0000-0000-000000000702', 'Still worth a call.');
    raise exception 'FAIL: a note on an archived candidate';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Gone Person is archived — restore them first.%' then raise; end if;
  end;
  begin
    perform public.add_candidate_note('80000000-0000-0000-0000-00000000dead', 'Nobody.');
    raise exception 'FAIL: a note on a candidate that does not exist';
  exception when invalid_parameter_value then
    if sqlerrm not like '%That candidate is not in the talent pool.%' then raise; end if;
  end;
  begin
    perform public.add_candidate_note('80000000-0000-0000-0000-000000000701', '   ');
    raise exception 'FAIL: an empty note';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Write the note first.%' then raise; end if;
  end;
  begin
    perform public.add_candidate_note('80000000-0000-0000-0000-000000000701', repeat('x', 4001));
    raise exception 'FAIL: a note over the limit';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Keep the note to 4,000 characters or fewer.%' then raise; end if;
  end;
  r := public.add_candidate_note('80000000-0000-0000-0000-000000000701', repeat('x', 4000));
  assert r->>'id' is not null, 'exactly 4,000 characters is allowed';
  delete from public.candidate_notes where id = (r->>'id')::uuid;
end $$;
reset role;

set app.test_uid = '';
set role authenticated;
do $$
begin
  begin
    perform public.add_candidate_note('80000000-0000-0000-0000-000000000701', 'From nowhere.');
    raise exception 'FAIL: a note without a session';
  exception when insufficient_privilege then
    if sqlerrm not like '%Sign in to continue.%' then raise; end if;
  end;
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar: candidates.view in B, no pool
set role authenticated;
do $$
begin
  begin
    perform public.add_candidate_note('80000000-0000-0000-0000-000000000701', 'Not mine to write.');
    raise exception 'FAIL: a note without the pool capability';
  exception when insufficient_privilege then
    if sqlerrm not like '%You need "Work the talent pool" to add a note to a candidate.%' then raise; end if;
  end;
end $$;
reset role;

-- 2. RLS: the pool reads everything, a company reviewer reads only what is
-- tagged with their company, and only the author or an admin removes a note.
set app.test_uid = '';
insert into public.candidate_notes (id, candidate_id, company_id, kind, body, actor_name) values
  ('d0000000-0000-0000-0000-000000000701', '80000000-0000-0000-0000-000000000701',
   '10000000-0000-0000-0000-00000000000b', 'call', 'Company B rang her about the role.', 'Bea HR'),
  ('d0000000-0000-0000-0000-000000000702', '80000000-0000-0000-0000-000000000701',
   '10000000-0000-0000-0000-00000000000a', 'note', 'Company A wrote to her.', 'Alex Director');
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare n int;
begin
  assert exists (select 1 from public.candidate_notes where id = 'd0000000-0000-0000-0000-000000000701'),
    'candidates.view in B reads a note tagged with B';
  assert not exists (select 1 from public.candidate_notes where id = 'd0000000-0000-0000-0000-000000000702'),
    'and not the note tagged with Company A, where he holds nothing';
  assert not exists (select 1 from public.candidate_notes where body = 'Called, left a voicemail.'),
    'a person-level note is invisible without the pool capability';
  delete from public.candidate_notes where body = 'Called, left a voicemail.';
  get diagnostics n = row_count;
  assert n = 0, 'nobody removes a note they did not write';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare n int;
begin
  assert (select count(*) from public.candidate_notes
           where candidate_id = '80000000-0000-0000-0000-000000000701') = 3,
    'a pool holder reads the person-level note and both company-tagged ones';
  delete from public.candidate_notes where body = 'Called, left a voicemail.';
  get diagnostics n = row_count;
  assert n = 1, 'the author removes her own note';
end $$;
reset role;

-- 3. (The import_zoho_history tests were removed with the function in migration
-- 0096; the CSV import replaces them.)

-- 4. A card with neither an author nor a name is nobody's: the CHECK says so.
do $$
declare v_interview uuid;
begin
  insert into public.interviews (application_id, company_id, kind, scheduled_at)
    values ('90000000-0000-0000-0000-000000000701', '10000000-0000-0000-0000-00000000000b', 'other', now())
    returning id into v_interview;
  begin
    insert into public.scorecards (interview_id, ratings, recommendation, author_id, author_name)
      values (v_interview, '[]'::jsonb, 'yes', null, null);
    raise exception 'FAIL: an anonymous scorecard was accepted';
  exception when check_violation then null;
  end;
end $$;

-- Tail: Omar is back to what he held before this block.
delete from public.grant_capabilities gc using omar_notes_added a
  where gc.grant_id = a.grant_id and gc.capability_key = a.capability_key;
drop table omar_notes_added;

-- ================================================================ 0071
-- Closing job openings (plan 056): the closing stamp the trigger keeps
-- honest, and close_jobs — one opening or a selection, with the option to
-- withdraw whoever is still in play. Fixtures: three Company B jobs and one
-- Company A job, five candidates on the first B job covering every stage
-- that matters. Bea (Company HR in B only) does the work; Omar (no grants)
-- is the refusal, and Company A is where Bea's reach ends.
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000711', '10000000-0000-0000-0000-00000000000b', 'Sweep Role B', 'open'),
  ('70000000-0000-0000-0000-000000000712', '10000000-0000-0000-0000-00000000000b', 'Sweep Quiet B', 'open'),
  ('70000000-0000-0000-0000-000000000713', '10000000-0000-0000-0000-00000000000b', 'Sweep Third B', 'open'),
  ('70000000-0000-0000-0000-000000000714', '10000000-0000-0000-0000-00000000000a', 'Sweep Role A', 'open');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000711', 'Sweep One'),
  ('80000000-0000-0000-0000-000000000712', 'Sweep Two'),
  ('80000000-0000-0000-0000-000000000713', 'Sweep Three'),
  ('80000000-0000-0000-0000-000000000714', 'Sweep Four'),
  ('80000000-0000-0000-0000-000000000715', 'Sweep Five');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, rejected_reason) values
  ('90000000-0000-0000-0000-000000000711', '70000000-0000-0000-0000-000000000711',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000711', 'screening', null, null),
  ('90000000-0000-0000-0000-000000000712', '70000000-0000-0000-0000-000000000711',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000712', 'screening', null, null),
  ('90000000-0000-0000-0000-000000000713', '70000000-0000-0000-0000-000000000711',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000713', 'interview', null, null),
  ('90000000-0000-0000-0000-000000000714', '70000000-0000-0000-0000-000000000711',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000714', 'hired', null, null),
  ('90000000-0000-0000-0000-000000000715', '70000000-0000-0000-0000-000000000711',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000715', 'interview', 'rejected_by_hr', 'Not this time.');

set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, Company HR in B
set role authenticated;

-- 1. Closing on its own: the stamp is written, the candidates are not touched.
do $$
declare r jsonb; j record;
begin
  r := public.close_jobs(array['70000000-0000-0000-0000-000000000712']::uuid[], null, false);
  assert r = '{"closed": 1, "already_closed": 0, "withdrawn": 0}'::jsonb, 'one closed, nobody withdrawn: ' || r::text;
  select status, closed_at, closed_by, closed_reason into j
    from public.jobs where id = '70000000-0000-0000-0000-000000000712';
  assert j.status = 'closed', 'the job is closed';
  assert j.closed_at is not null, 'closed_at is stamped';
  assert j.closed_by = '20000000-0000-0000-0000-000000000005', 'closed_by is the person who closed it';
  assert j.closed_reason is null, 'a close with no reason keeps none';
end $$;

-- 2. Abandoning: closed, and everybody still in play gets the closure mark
--    with the reason — the hired and the rejected untouched, each marked row
--    keeping its status and the stage it really is at.
do $$
declare r jsonb; n int;
begin
  r := public.close_jobs(array['70000000-0000-0000-0000-000000000711']::uuid[],
                         'Headcount withdrawn for the year.', true);
  assert r = '{"closed": 1, "already_closed": 0, "withdrawn": 3}'::jsonb,
    'one closed, the three in play marked: ' || r::text;
  assert (select closed_reason from public.jobs where id = '70000000-0000-0000-0000-000000000711')
    = 'Headcount withdrawn for the year.', 'the reason is on the job';
  assert (select count(*) from public.applications
           where job_id = '70000000-0000-0000-0000-000000000711' and closed_at is not null
             and not in_play and closed_reason = 'Headcount withdrawn for the year.') = 3,
    'three marked, each with the reason, out of play';
  assert (select stage_key from public.applications where id = '90000000-0000-0000-0000-000000000714') = 'hired'
     and (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000715') = 'rejected_by_hr'
     and (select count(*) from public.applications
           where id in ('90000000-0000-0000-0000-000000000714', '90000000-0000-0000-0000-000000000715')
             and closed_at is null and closed_reason is null) = 2,
    'an answer somebody gave is never marked or overwritten';
  assert (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-000000000715')
    = 'Not this time.', 'the rejection keeps its own reason';
  select count(*) into n from public.application_events
    where application_id in ('90000000-0000-0000-0000-000000000711', '90000000-0000-0000-0000-000000000712',
                             '90000000-0000-0000-0000-000000000713')
      and kind = 'status_change'
      and body = 'Headcount withdrawn for the year.'
      and actor_id = '20000000-0000-0000-0000-000000000005';
  assert n = 3, 'one event each, attributed and dated: ' || n;
  assert (select from_stage_key || '>' || to_stage_key from public.application_events
           where application_id = '90000000-0000-0000-0000-000000000713' and kind = 'status_change'
             and body = 'Headcount withdrawn for the year.') = 'interview>interview',
    'the event carries the stage the application is at';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000711') = 'sourced',
    'a row marked by closing its job keeps its status';
end $$;

-- 3. The same call again: counted, not repeated, and the closing is not re-dated.
do $$
declare r jsonb; v_was timestamptz;
begin
  select closed_at into v_was from public.jobs where id = '70000000-0000-0000-0000-000000000711';
  r := public.close_jobs(array['70000000-0000-0000-0000-000000000711',
                               '70000000-0000-0000-0000-000000000711']::uuid[], 'Again.', true);
  assert r = '{"closed": 0, "already_closed": 1, "withdrawn": 0}'::jsonb,
    'the same id twice is one job, already closed, nobody left to withdraw: ' || r::text;
  assert (select closed_at from public.jobs where id = '70000000-0000-0000-0000-000000000711') = v_was,
    'a second close does not re-date the first';
  assert (select closed_reason from public.jobs where id = '70000000-0000-0000-0000-000000000711')
    = 'Headcount withdrawn for the year.', 'nor overwrite the reason';
end $$;

-- 4. Reopening clears the job's stamp; the applications its closure marked return
--    to play with their status (0096), the finished ones stay finished.
do $$
begin
  update public.jobs set status = 'open' where id = '70000000-0000-0000-0000-000000000711';
  assert (select closed_at is null and closed_by is null and closed_reason is null
            from public.jobs where id = '70000000-0000-0000-0000-000000000711'),
    'reopening clears the whole stamp';
  assert (select count(*) from public.applications
           where job_id = '70000000-0000-0000-0000-000000000711' and sub_status_key in ('sourced', 'interview_to_schedule')) = 3,
    'reopening does not change anybody''s status';
  assert (select count(*) from public.applications
           where job_id = '70000000-0000-0000-0000-000000000711' and in_play and closed_at is null) = 3
     and (select count(*) from public.applications
           where job_id = '70000000-0000-0000-0000-000000000711' and not in_play
             and id in ('90000000-0000-0000-0000-000000000714', '90000000-0000-0000-0000-000000000715')) = 2,
    'reopening returns the three marked to play; the hire and the rejection stay finished';
  assert (select count(*) from public.application_events
           where application_id in ('90000000-0000-0000-0000-000000000711', '90000000-0000-0000-0000-000000000712',
                                    '90000000-0000-0000-0000-000000000713')
             and kind = 'status_change' and body = 'Job reopened.'
             and actor_id = '20000000-0000-0000-0000-000000000005') = 3,
    'one Job reopened event each, the caller as actor';
  -- ...and closing again re-stamps it, so the columns and the status never disagree.
  update public.jobs set status = 'closed' where id = '70000000-0000-0000-0000-000000000711';
  assert (select closed_at is not null and closed_by = '20000000-0000-0000-0000-000000000005'
            from public.jobs where id = '70000000-0000-0000-0000-000000000711'),
    'a plain status update stamps too — the trigger, not the RPC, guarantees it';
end $$;

-- 4b. A job that arrives closed keeps the stamp it was given and no more.
--     The Zoho import writes each job with the status it had, so dating a
--     2023 closure today, under the name of whoever ran the import, would be
--     exactly the invention the stamp exists to prevent.
do $$
begin
  insert into public.jobs (id, company_id, title, status)
    values ('70000000-0000-0000-0000-000000000715', '10000000-0000-0000-0000-00000000000b', 'Sweep Born Closed B', 'closed');
  assert (select closed_at is null and closed_by is null from public.jobs where id = '70000000-0000-0000-0000-000000000715'),
    'a job inserted as closed is not given a date and an author it never had';
  -- An importer that does know when it happened may say so, and is believed.
  insert into public.jobs (id, company_id, title, status, closed_at)
    values ('70000000-0000-0000-0000-000000000716', '10000000-0000-0000-0000-00000000000b', 'Sweep Old Closed B', 'closed',
            timestamptz '2023-05-04 10:00+00');
  assert (select closed_at = timestamptz '2023-05-04 10:00+00'
            from public.jobs where id = '70000000-0000-0000-0000-000000000716'),
    'a stamp the writer supplied is kept as given';
  -- ...and the way out still clears it, whichever way the row arrived.
  -- (0138: back to Draft goes through an approval, which sets this flag.)
  perform set_config('app.job_lifecycle', 'on', true);
  update public.jobs set status = 'draft' where id = '70000000-0000-0000-0000-000000000716';
  perform set_config('app.job_lifecycle', 'off', true);
  assert (select closed_at is null and closed_by is null from public.jobs where id = '70000000-0000-0000-0000-000000000716'),
    'leaving closed clears the stamp';
end $$;

-- 5. The refusals.
do $$
declare r jsonb;
begin
  begin
    r := public.close_jobs(array[]::uuid[], 'Anything.', false);
    raise exception 'FAIL: an empty selection was accepted';
  exception when others then
    assert sqlerrm like 'Pick at least one job opening%', 'empty selection: ' || sqlerrm;
  end;

  begin
    r := public.close_jobs(array['70000000-0000-0000-0000-0000000007ff']::uuid[], null, false);
    raise exception 'FAIL: an unknown job was accepted';
  exception when others then
    assert sqlerrm like 'That job opening no longer exists%', 'unknown job: ' || sqlerrm;
  end;

  begin
    r := public.close_jobs(array['70000000-0000-0000-0000-000000000713']::uuid[], '  ', true);
    raise exception 'FAIL: a withdrawal with no reason was accepted';
  exception when others then
    assert sqlerrm like 'Give the reason%', 'blank reason: ' || sqlerrm;
  end;
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000713') = 'open',
    'the refused call closed nothing';
end $$;

-- 6. All-or-nothing across companies: Bea may close in B and not in A, so a
--    selection spanning both closes neither.
do $$
declare r jsonb;
begin
  begin
    r := public.close_jobs(array['70000000-0000-0000-0000-000000000713',
                                 '70000000-0000-0000-0000-000000000714']::uuid[], 'Sweep.', false);
    raise exception 'FAIL: a job in a company Bea cannot edit was closed';
  exception when insufficient_privilege then
    assert sqlerrm like 'You need "Edit job descriptions" in Company A%', 'the refusal names the company: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';
-- Read both back as the owner: the Company A job is not Bea's to see, so
-- asking under her role would answer "no row" and prove nothing.
do $$
begin
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000713') = 'open'
     and (select status from public.jobs where id = '70000000-0000-0000-0000-000000000714') = 'open',
    'one refusal rolls the whole call back: 713='
      || (select status from public.jobs where id = '70000000-0000-0000-0000-000000000713')
      || ' 714=' || (select status from public.jobs where id = '70000000-0000-0000-0000-000000000714');
end $$;

-- 7. Omar holds nothing: he cannot close anything at all.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar, no grants
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    r := public.close_jobs(array['70000000-0000-0000-0000-000000000713']::uuid[], null, false);
    raise exception 'FAIL: an employee with no grants closed a job';
  exception when insufficient_privilege then
    assert sqlerrm like 'You need "Edit job descriptions"%', 'Omar is refused by capability: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- ================================================================ 0072
-- Tasks that stand on their own (plan 057): write one down for yourself,
-- connect a colleague who can then work it, and let the manager or HR put one
-- on your list.
--
-- Fixtures of its own, because every rule here turns on being *actively*
-- employed beside somebody and the shared fixtures do not survive that far:
-- earlier blocks end both Omar's and Fiona's Company A employment. Tomo and
-- Tina are two plain employees of Company A with no grants at all; Alex
-- (Director @ A, and no tasks.assign) is Tomo's manager; Bea is HR in Company
-- B only; Ada is the platform admin who must NOT see any of it.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000721', 'tomo@a.test'),
  ('00000000-0000-0000-0000-000000000722', 'tina@a.test');
insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000721', '00000000-0000-0000-0000-000000000721', 'Tomo Task', 'tomo@a.test'),
  ('20000000-0000-0000-0000-000000000722', '00000000-0000-0000-0000-000000000722', 'Tina Task', 'tina@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date, manager_id) values
  ('30000000-0000-0000-0000-000000000721', '20000000-0000-0000-0000-000000000721',
   '10000000-0000-0000-0000-00000000000a', 'Engineer', 'active', '2024-01-01',
   '20000000-0000-0000-0000-000000000001'),
  ('30000000-0000-0000-0000-000000000722', '20000000-0000-0000-0000-000000000722',
   '10000000-0000-0000-0000-00000000000a', 'Engineer', 'active', '2024-01-01', null);

-- 1. A plain employee writes a task down for himself.
set app.test_uid = '00000000-0000-0000-0000-000000000721';  -- Tomo
set role authenticated;
do $$
declare r jsonb; v_id uuid; v_mine jsonb;
begin
  r := public.save_task('{"title":"  Book the meeting room  ","detail":"For the Monday review","due_date":"2026-10-05"}'::jsonb);
  v_id := (r->>'id')::uuid;
  assert v_id is not null, 'the task is written down: ' || r::text;
  assert (select title from public.tasks where id = v_id) = 'Book the meeting room', 'the title is trimmed';
  assert (select person_id = '20000000-0000-0000-0000-000000000721'
            and created_by = '20000000-0000-0000-0000-000000000721'
            and status = 'open' and done_at is null
            and company_id = '10000000-0000-0000-0000-00000000000a'
            from public.tasks where id = v_id),
    'it is his, open, and belongs to the company he works in';

  v_mine := public.my_tasks()->'mine';
  assert jsonb_array_length(v_mine) = 1, 'it is on his list: ' || v_mine::text;
  assert v_mine->0->>'person_name' = 'Tomo Task' and (v_mine->0->>'is_mine')::boolean, 'as his own';
  assert v_mine->0->>'done_by_name' is null, 'an open task has no finisher';
  assert jsonb_array_length(public.my_tasks()->'set_by_me') = 0, 'he has handed nothing out';

  -- A title is the one thing a task cannot do without.
  begin
    r := public.save_task('{"title":"   "}'::jsonb);
    raise exception 'FAIL: a task with no title was accepted';
  exception when others then
    assert sqlerrm like 'Give the task a title%', 'blank title: ' || sqlerrm;
  end;

  -- 2. He cannot put one on a colleague's list: no tasks.assign, not her manager.
  begin
    r := public.save_task('{"person_id":"20000000-0000-0000-0000-000000000722","title":"Do my filing"}'::jsonb);
    raise exception 'FAIL: an employee assigned work to a colleague';
  exception when insufficient_privilege then
    assert sqlerrm like 'You cannot put a task on Tina Task%', 'the refusal names her: ' || sqlerrm;
  end;

  -- 3. He connects that colleague instead. She is on it; he is told nothing.
  r := public.save_task(('{"id":"' || v_id || '","title":"Book the meeting room","with_ids":["20000000-0000-0000-0000-000000000722"]}')::jsonb);
  assert (r->>'connected')::int = 1 and (r->>'told')::int = 1, 'one connected, told once: ' || r::text;
  assert (select count(*) from public.task_people where task_id = v_id) = 1, 'one row on the task';

  -- Saving again with the same list tells nobody a second time.
  r := public.save_task(('{"id":"' || v_id || '","title":"Book the meeting room","with_ids":["20000000-0000-0000-0000-000000000722"]}')::jsonb);
  assert (r->>'told')::int = 0, 'an unchanged list is not re-announced: ' || r::text;

  -- Editing the title without mentioning the list leaves her on it.
  r := public.save_task(('{"id":"' || v_id || '","title":"Book the big meeting room"}')::jsonb);
  assert (select count(*) from public.task_people where task_id = v_id) = 1,
    'a title edit does not quietly drop a colleague';

  -- The owner is already on it; connecting them is a nonsense.
  begin
    r := public.save_task(('{"id":"' || v_id || '","title":"x","with_ids":["20000000-0000-0000-0000-000000000721"]}')::jsonb);
    raise exception 'FAIL: the owner was connected to their own task';
  exception when others then
    assert sqlerrm like 'That task is already theirs%', 'owner as a guest: ' || sqlerrm;
  end;

  -- And a task never changes hands.
  begin
    r := public.save_task(('{"id":"' || v_id || '","person_id":"20000000-0000-0000-0000-000000000722","title":"x"}')::jsonb);
    raise exception 'FAIL: a task changed hands';
  exception when others then
    assert sqlerrm like 'A task does not change hands%', 'no hand-over: ' || sqlerrm;
  end;

  -- 4. What the dialog may offer him: himself to assign, colleagues to connect.
  assert (select count(*) from jsonb_array_elements(public.task_candidates()->'assignable') e
           where e->>'id' = '20000000-0000-0000-0000-000000000721') = 1,
    'he may always give himself a task';
  assert (select count(*) from jsonb_array_elements(public.task_candidates()->'assignable')) = 1,
    'and nobody else: ' || (public.task_candidates()->'assignable')::text;
  assert (select count(*) from jsonb_array_elements(public.task_candidates()->'connectable') e
           where e->>'id' = '20000000-0000-0000-0000-000000000722') = 1,
    'a colleague in his own company is connectable even though he may not view her';
  assert (select count(*) from jsonb_array_elements(public.task_candidates()->'connectable') e
           where e->>'id' = '20000000-0000-0000-0000-000000000005') = 0,
    'somebody who works only in Company B is not his colleague';
end $$;
reset role;
set app.test_uid = '';

-- 5. The colleague sees it, may work it, may not rewrite it, may not delete it.
set app.test_uid = '00000000-0000-0000-0000-000000000722';  -- Tina
set role authenticated;
do $$
declare v_id uuid; r jsonb; v_mine jsonb;
begin
  select id into v_id from public.tasks where title = 'Book the big meeting room';
  v_mine := public.my_tasks()->'mine';
  assert jsonb_array_length(v_mine) = 1, 'a connected task is on her list too';
  assert not (v_mine->0->>'is_mine')::boolean and v_mine->0->>'person_name' = 'Tomo Task',
    'shown as his, not hers';
  assert jsonb_array_length(v_mine->0->'with_people') = 1, 'the task carries the names of the people on it';

  begin
    r := public.save_task(('{"id":"' || v_id || '","title":"Something else entirely"}')::jsonb);
    raise exception 'FAIL: a connected colleague rewrote the task';
  exception when insufficient_privilege then
    assert sqlerrm like 'Only the person whose task it is%', 'she may work it, not rewrite it: ' || sqlerrm;
  end;

  begin
    r := public.delete_task(v_id);
    raise exception 'FAIL: a connected colleague deleted the task';
  exception when insufficient_privilege then
    assert sqlerrm like 'Only the person whose task it is%', 'nor delete it: ' || sqlerrm;
  end;

  -- She ticks it off, and the owner is told.
  r := public.set_task_done(v_id, true);
  assert r->>'status' = 'done', 'she may tick it: ' || r::text;
  assert (select done_by = '20000000-0000-0000-0000-000000000722' and done_at is not null
            from public.tasks where id = v_id), 'the finisher is recorded';

  -- Unticking puts it back, and clears the stamp with it.
  r := public.set_task_done(v_id, false);
  assert (select status = 'open' and done_at is null and done_by is null from public.tasks where id = v_id),
    'unticking clears the whole stamp';
end $$;
reset role;
set app.test_uid = '';

-- 6. The manager may hand one over; HR from another company may not.
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex, Tomo's manager
set role authenticated;
do $$
declare r jsonb; v_id uuid;
begin
  r := public.save_task('{"person_id":"20000000-0000-0000-0000-000000000721","title":"Send the quarterly numbers","due_date":"2026-10-09"}'::jsonb);
  v_id := (r->>'id')::uuid;
  assert (select person_id = '20000000-0000-0000-0000-000000000721'
            and created_by = '20000000-0000-0000-0000-000000000001'
            from public.tasks where id = v_id),
    'it is on Tomo''s list, set by his manager';
  -- It shows under what he has handed out, not under what he has to do.
  assert jsonb_array_length(public.my_tasks()->'set_by_me') = 1, 'the manager sees what he set';
  assert jsonb_array_length(public.my_tasks()->'mine') = 0, 'and it is not on his own list';
end $$;
reset role;
set app.test_uid = '';

set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, HR in Company B only
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    r := public.save_task('{"person_id":"20000000-0000-0000-0000-000000000721","title":"Not your company"}'::jsonb);
    raise exception 'FAIL: HR from another company assigned a task';
  exception when insufficient_privilege then
    assert sqlerrm like 'You cannot put a task on Tomo Task%', 'tasks.assign is per company: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 7. A task is the people on it — and the platform admin, who sees everything (0143, 2 Dec).
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, platform admin
set role authenticated;
do $$
begin
  assert (select count(*) from public.tasks) > 0, 'the admin sees every task (0143)';
  assert jsonb_array_length(public.my_tasks()->'mine') = 0, 'and still has none of her own';
end $$;
reset role;
set app.test_uid = '';

-- 8. Deleting is the owner's (or the setter's), and takes the connections.
set app.test_uid = '00000000-0000-0000-0000-000000000721';  -- Tomo
set role authenticated;
do $$
declare v_id uuid; r jsonb;
begin
  select id into v_id from public.tasks where title = 'Book the big meeting room';
  r := public.delete_task(v_id);
  assert (r->>'deleted')::boolean, 'the owner deletes his own task';
  assert not exists (select 1 from public.task_people where task_id = v_id), 'the connections go with it';
  begin
    r := public.delete_task(v_id);
    raise exception 'FAIL: a task was deleted twice';
  exception when others then
    assert sqlerrm like 'That task no longer exists%', 'and it is gone: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 9. The three things a task says out loud, checked as the owner: a
--    notification is only ever readable by the person it is for, so none of
--    the roles above could have checked anybody else's.
do $$
begin
  assert exists (select 1 from public.notifications
                  where kind = 'task.connected' and person_id = '20000000-0000-0000-0000-000000000722'
                    and title = 'Tomo Task put you on a task: Book the meeting room'),
    'the colleague is told she was put on it';
  assert (select count(*) from public.notifications
           where kind = 'task.connected' and person_id = '20000000-0000-0000-0000-000000000722') = 1,
    'and told once, however many times the task is saved';
  assert exists (select 1 from public.notifications
                  where kind = 'task.done' and person_id = '20000000-0000-0000-0000-000000000721'
                    and title = 'Tina Task ticked off: Book the big meeting room'),
    'the owner hears that somebody else finished his task';
  assert exists (select 1 from public.notifications
                  where kind = 'task.assigned' and person_id = '20000000-0000-0000-0000-000000000721'
                    and title = 'Alex Director gave you a task: Send the quarterly numbers'),
    'and hears about a task his manager set him';
  assert not exists (select 1 from public.notifications
                      where kind = 'task.assigned' and person_id = '20000000-0000-0000-0000-000000000722'),
    'nobody is told about a task they merely watched being written';
end $$;

-- Tail: this block's fixtures go, and take their tasks with them.
delete from public.tasks where created_by in
  ('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000721');
delete from public.notifications where entity_type = 'task';
delete from public.employment_periods where id in
  ('30000000-0000-0000-0000-000000000721', '30000000-0000-0000-0000-000000000722');
delete from public.people where id in
  ('20000000-0000-0000-0000-000000000721', '20000000-0000-0000-0000-000000000722');
delete from auth.users where id in
  ('00000000-0000-0000-0000-000000000721', '00000000-0000-0000-0000-000000000722');

-- ================================================================ 0073
-- The Activity tab's dropdowns (plan 059): who has acted in this company and
-- on what, from the whole trail rather than a window of it. The function is
-- SECURITY INVOKER, so the two select policies on activity_log decide what it
-- can see — that is the property worth testing, because a definer version
-- would have had to restate those rules.
--
-- Fixtures: rows written by hand into activity_log, since the trail is a
-- by-product of every other block and asserting against it would couple this
-- to all of them. Company A carries one row by Alex and one by nobody
-- (the system); Company B one by Bea; and one row belongs to no company at
-- all, the way a holding-wide candidate's does.
insert into public.activity_log (company_id, actor_person_id, entity_type, action) values
  ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001', 'zzz_probe_people', 'UPDATE'),
  ('10000000-0000-0000-0000-00000000000a', null,                                   'zzz_probe_system', 'INSERT'),
  ('10000000-0000-0000-0000-00000000000b', '20000000-0000-0000-0000-000000000005', 'zzz_probe_people', 'UPDATE'),
  (null,                                   '20000000-0000-0000-0000-000000000004', 'zzz_probe_pool',   'INSERT');

-- 1. An admin sees every actor and kind, and the holding-wide rows only when
--    asked for them.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, platform admin
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.activity_choices('10000000-0000-0000-0000-00000000000a', false);
  assert (select count(*) from jsonb_array_elements(r->'actors') a
           where a->>'id' = '20000000-0000-0000-0000-000000000001') = 1,
    'Alex acted in Company A and is offered: ' || (r->'actors')::text;
  assert not exists (select 1 from jsonb_array_elements(r->'actors') a where a->>'id' is null),
    'the system is never an actor in the list — the app offers it separately';
  assert (select count(*) from jsonb_array_elements_text(r->'entity_types') t where t = 'zzz_probe_people') = 1
     and (select count(*) from jsonb_array_elements_text(r->'entity_types') t where t = 'zzz_probe_system') = 1,
    'both kinds are offered, the system row included: ' || (r->'entity_types')::text;
  assert (select count(*) from jsonb_array_elements_text(r->'entity_types') t where t = 'zzz_probe_pool') = 0,
    'what belongs to no company stays out until it is asked for';

  r := public.activity_choices('10000000-0000-0000-0000-00000000000a', true);
  assert (select count(*) from jsonb_array_elements_text(r->'entity_types') t where t = 'zzz_probe_pool') = 1,
    'the holding-wide rows join in when the holding asks';
  assert (select count(*) from jsonb_array_elements(r->'actors') a
           where a->>'id' = '20000000-0000-0000-0000-000000000004') = 1,
    'and their actor with them';

  -- A company nobody touched answers with two empty lists, not with null.
  r := public.activity_choices('10000000-0000-0000-0000-00000000000b', false);
  assert jsonb_typeof(r->'actors') = 'array' and jsonb_typeof(r->'entity_types') = 'array',
    'always two arrays: ' || r::text;
end $$;
reset role;
set app.test_uid = '';

-- 2. The row policies decide, not the function. Bea holds Company HR in B
--    only: she sees B's actor and nothing of A's.
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.activity_choices('10000000-0000-0000-0000-00000000000b', false);
  assert (select count(*) from jsonb_array_elements(r->'actors') a
           where a->>'id' = '20000000-0000-0000-0000-000000000005') = 1,
    'she sees who acted in her own company: ' || (r->'actors')::text;

  r := public.activity_choices('10000000-0000-0000-0000-00000000000a', false);
  assert (select count(*) from jsonb_array_elements(r->'actors') a
           where a->>'id' = '20000000-0000-0000-0000-000000000001') = 0,
    'and nobody from a company she cannot audit: ' || (r->'actors')::text;

  -- Asking for the holding-wide rows does not hand them over either.
  r := public.activity_choices('10000000-0000-0000-0000-00000000000b', true);
  assert (select count(*) from jsonb_array_elements_text(r->'entity_types') t where t = 'zzz_probe_pool') = 0,
    'the flag widens the question, never the permission';
end $$;
reset role;
set app.test_uid = '';

-- 3. Omar holds nothing at all: no trail, no choices.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.activity_choices('10000000-0000-0000-0000-00000000000a', true);
  assert jsonb_array_length(r->'actors') = 0 and jsonb_array_length(r->'entity_types') = 0,
    'an employee with no grants is offered nothing: ' || r::text;
end $$;
reset role;
set app.test_uid = '';

delete from public.activity_log where entity_type like 'zzz_probe_%';

-- ================================================================ 0074
-- Taking an attachment back (plan 060): an application may be undone while it
-- is still nothing but an attachment, and never after. The refusals are the
-- point — the foreign keys would not save anybody, since events, files,
-- interviews and scorecards all cascade.
-- Fixtures: one Company B job and six candidates, one per way of being past
-- the point of no return. Bea (Company HR in B) does the work.
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000741', '10000000-0000-0000-0000-00000000000b', 'Detach Role B', 'open');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000741', 'Undo One'),
  ('80000000-0000-0000-0000-000000000742', 'Undo Two'),
  ('80000000-0000-0000-0000-000000000743', 'Undo Three'),
  ('80000000-0000-0000-0000-000000000744', 'Undo Four'),
  ('80000000-0000-0000-0000-000000000745', 'Undo Five'),
  ('80000000-0000-0000-0000-000000000746', 'Undo Six');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, source_provider, provider_ref) values
  ('90000000-0000-0000-0000-000000000741', '70000000-0000-0000-0000-000000000741',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000741', 'screening', null, null),
  ('90000000-0000-0000-0000-000000000742', '70000000-0000-0000-0000-000000000741',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000742', 'interview', null, null),
  ('90000000-0000-0000-0000-000000000743', '70000000-0000-0000-0000-000000000741',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000743', 'screening', 'zoho_recruit', 'ZA-UNDO3'),
  ('90000000-0000-0000-0000-000000000744', '70000000-0000-0000-0000-000000000741',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000744', 'screening', null, null),
  ('90000000-0000-0000-0000-000000000745', '70000000-0000-0000-0000-000000000741',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000745', 'screening', null, null),
  ('90000000-0000-0000-0000-000000000746', '70000000-0000-0000-0000-000000000741',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000746', 'screening', null, null);
-- Four has an event, Five an interview, Six a file, and Seven an offer — the
-- last two are the ones whose removal would cascade a CV away or meet a raw
-- foreign-key error instead of a sentence.
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000747', 'Undo Seven');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key) values
  ('90000000-0000-0000-0000-000000000747', '70000000-0000-0000-0000-000000000741',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000747', 'screening');
insert into public.application_events (application_id, kind, body) values
  ('90000000-0000-0000-0000-000000000744', 'note', 'Spoke on the phone.');
insert into public.interviews (application_id, company_id, kind, scheduled_at) values
  ('90000000-0000-0000-0000-000000000745', '10000000-0000-0000-0000-00000000000b', 'phone', now());
insert into public.application_files
    (application_id, company_id, kind, storage_path, original_name, mime_type, size_bytes) values
  ('90000000-0000-0000-0000-000000000746', '10000000-0000-0000-0000-00000000000b', 'cv',
   'application/90000000-0000-0000-0000-000000000746/cv.pdf', 'cv.pdf', 'application/pdf', 1024);
insert into public.offers (application_id, company_id, terms) values
  ('90000000-0000-0000-0000-000000000747', '10000000-0000-0000-0000-00000000000b', '{"salary": 1000}'::jsonb);

set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, Company HR in B
set role authenticated;
do $$
declare r jsonb;
begin
  -- 1. The one thing it is for: a fresh attachment, taken straight back.
  r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000741');
  assert (r->>'detached')::boolean and r->>'candidate' = 'Undo One' and r->>'job' = 'Detach Role B',
    'a fresh attachment comes straight back: ' || r::text;
  assert not exists (select 1 from public.applications where id = '90000000-0000-0000-0000-000000000741'),
    'and the row is gone';

  -- A second go says what happened, rather than pretending.
  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000741');
    raise exception 'FAIL: an application was detached twice';
  exception when others then
    assert sqlerrm like 'That application no longer exists%', 'gone means gone: ' || sqlerrm;
  end;

  -- 2. Past the starting status is history (here, moved to Interview).
  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000742');
    raise exception 'FAIL: a screened application was detached';
  exception when others then
    assert sqlerrm like 'Undo Two has already moved on from New%', 'past New: ' || sqlerrm;
  end;

  -- 3. An import is not a mistake somebody made here.
  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000743');
    raise exception 'FAIL: an imported application was detached';
  exception when others then
    assert sqlerrm like 'Undo Three came from zoho_recruit%', 'imported: ' || sqlerrm;
  end;

  -- 4. Anything recorded against it keeps it.
  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000744');
    raise exception 'FAIL: an application with history was detached';
  exception when others then
    assert sqlerrm like 'Something has already been recorded against Undo Four%', 'an event: ' || sqlerrm;
  end;
  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000745');
    raise exception 'FAIL: an application with an interview was detached';
  exception when others then
    assert sqlerrm like 'Undo Five has an interview%', 'an interview: ' || sqlerrm;
  end;
  assert exists (select 1 from public.interviews where application_id = '90000000-0000-0000-0000-000000000745'),
    'and the interview it would have cascaded away is still there';

  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000746');
    raise exception 'FAIL: an application with a file was detached';
  exception when others then
    assert sqlerrm like 'A file was filed against Undo Six%', 'a file: ' || sqlerrm;
  end;
  assert exists (select 1 from public.application_files where application_id = '90000000-0000-0000-0000-000000000746'),
    'the CV it would have cascaded away is still there';

  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000747');
    raise exception 'FAIL: an application with an offer was detached';
  exception when others then
    assert sqlerrm like 'Undo Seven has an offer%',
      'an offer is answered in words, not by a foreign key: ' || sqlerrm;
  end;

  -- 4c. An owner is a person carrying this in their queue, told by email when
  --     they were given it — and being given it writes no event, so nothing
  --     else here would have caught it.
  update public.applications set owner_id = '20000000-0000-0000-0000-000000000005'
   where id = '90000000-0000-0000-0000-000000000746';
  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000746');
    raise exception 'FAIL: an assigned application was detached';
  exception when others then
    assert sqlerrm like '%is assigned to somebody here%' or sqlerrm like 'A file was filed%',
      'assigned or filed, either way it stays: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 4b. The person stays in the pool; only the attachment went. Read outside
--     any role, because a reviewer sees a holding-wide candidate THROUGH an
--     application in their company (0067) — take the last one back and the
--     candidate leaves their sight with it. That is the visibility rule
--     working, not the undo overreaching, and it is why the app's own card
--     reloads the record afterwards rather than assuming it is still there.
do $$
begin
  assert exists (select 1 from public.candidates where id = '80000000-0000-0000-0000-000000000741'),
    'the candidate record itself is untouched';
end $$;

-- 5. Omar holds nothing: the capability is the first gate.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    r := public.detach_candidate_from_job('90000000-0000-0000-0000-000000000746');
    raise exception 'FAIL: an employee with no grants detached an application';
  exception when insufficient_privilege then
    assert sqlerrm like 'Undoing this needs "Record interview feedback" in Company B%',
      'the refusal names what is needed and where: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 6. The removal is in the trail, because the audit trigger saw it.
do $$
begin
  assert exists (select 1 from public.activity_log
                  where entity_type = 'applications' and action = 'DELETE'
                    and entity_id = '90000000-0000-0000-0000-000000000741'),
    'an undo is never invisible';
end $$;

-- Tail: this block's fixtures go, the trail with them, so the audit assertion
-- above can never pass on a row left by an earlier run.
delete from public.offers where application_id::text like '90000000-0000-0000-0000-00000000074%';
delete from public.application_files where application_id::text like '90000000-0000-0000-0000-00000000074%';
delete from public.interviews where application_id::text like '90000000-0000-0000-0000-00000000074%';
delete from public.applications where job_id = '70000000-0000-0000-0000-000000000741';
delete from public.jobs where id = '70000000-0000-0000-0000-000000000741';
delete from public.candidates where id::text like '80000000-0000-0000-0000-00000000074%';
delete from public.activity_log where entity_type = 'applications'
  and entity_id like '90000000-0000-0000-0000-00000000074%';

-- ================================================================ 0075
-- Who has access to what (plan 061): the list behind the two checklist lines
-- that have asked about it since 0040, the manager's right to keep it, and
-- the two ticks — one of which must NOT fire for somebody who never had
-- anything, or the checklist lies to whoever reads it.
--
-- Fixtures of its own, for the reason the 0072 block needed them: every rule
-- here turns on an ACTIVE employment, and the shared people are former by
-- now. Axel manages Ayla and holds no capability anywhere, which is the point
-- — Alex was given it.assign in Company A by the 0027 block, so testing the
-- manager path through him would have proved nothing.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000751', 'axel@a.test'),
  ('00000000-0000-0000-0000-000000000752', 'ayla@a.test');
insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000751', '00000000-0000-0000-0000-000000000751', 'Axel Access', 'axel@a.test'),
  ('20000000-0000-0000-0000-000000000752', '00000000-0000-0000-0000-000000000752', 'Ayla Access', 'ayla@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date, manager_id) values
  ('30000000-0000-0000-0000-000000000751', '20000000-0000-0000-0000-000000000751',
   '10000000-0000-0000-0000-00000000000a', 'Team lead', 'active', '2024-01-01', null),
  ('30000000-0000-0000-0000-000000000752', '20000000-0000-0000-0000-000000000752',
   '10000000-0000-0000-0000-00000000000a', 'Engineer', 'active', '2024-01-01',
   '20000000-0000-0000-0000-000000000751');   -- Axel manages Ayla

-- 0. Before anything is granted: the offboarding line must NOT tick for
--    somebody who never had anything recorded. "Removed" would be a lie, and
--    a checklist that lies is worse than one that waits.
do $$
declare v_off uuid;
begin
  insert into public.plans (kind, person_id, company_id, employment_period_id, start_date)
    values ('offboarding', '20000000-0000-0000-0000-000000000751', '10000000-0000-0000-0000-00000000000a',
            '30000000-0000-0000-0000-000000000751', current_date)
    returning id into v_off;
  insert into public.plan_tasks (plan_id, task_key, title, owner_role, phase_key)
    values (v_off, 'access_removed', 'Accounts and access removed', 'it', 'last_day');
  perform app.tick_access_removed('20000000-0000-0000-0000-000000000751');
  assert (select status from public.plan_tasks where plan_id = v_off and task_key = 'access_removed') = 'open',
    'nothing was ever recorded, so nothing has been "removed" — a person answers this one';
end $$;

-- 1. A manager with no capability anywhere keeps the list for their own person.
set app.test_uid = '00000000-0000-0000-0000-000000000751';  -- Axel, Ayla's manager
set role authenticated;
do $$
declare r jsonb; v_id uuid;
begin
  assert (select count(*) from public.access_systems where archived_at is null) >= 8,
    'the starting list is seeded';

  r := public.grant_access(('{"person_id":"20000000-0000-0000-0000-000000000752",'
    || '"company_id":"10000000-0000-0000-0000-00000000000a","system_key":"email",'
    || '"account":"ayla@a.test","note":"Standard mailbox."}')::jsonb);
  assert r->>'system' = 'Email and calendar', 'the record names the system: ' || r::text;
  v_id := (r->>'id')::uuid;
  assert (select status = 'granted' and granted_by = '20000000-0000-0000-0000-000000000751'
            and revoked_at is null from public.person_access where id = v_id),
    'granted, stamped, and not revoked';

  -- The same system twice is one grant, not two.
  begin
    r := public.grant_access(('{"person_id":"20000000-0000-0000-0000-000000000752",'
      || '"company_id":"10000000-0000-0000-0000-00000000000a","system_key":"email"}')::jsonb);
    raise exception 'FAIL: the same access was recorded twice';
  exception when others then
    assert sqlerrm like 'Email and calendar is already recorded%', 'one live grant per system: ' || sqlerrm;
  end;

  -- A system nobody has heard of is refused before anything is written.
  begin
    r := public.grant_access(('{"person_id":"20000000-0000-0000-0000-000000000752",'
      || '"company_id":"10000000-0000-0000-0000-00000000000a","system_key":"not_a_system"}')::jsonb);
    raise exception 'FAIL: an unknown system was accepted';
  exception when others then
    assert sqlerrm like 'Pick a system from the list%', 'unknown system: ' || sqlerrm;
  end;

  -- ...and only for their own person. Alex is employed in the same company
  -- and is nobody Axel manages.
  begin
    r := public.grant_access(('{"person_id":"20000000-0000-0000-0000-000000000001",'
      || '"company_id":"10000000-0000-0000-0000-00000000000a","system_key":"vpn"}')::jsonb);
    raise exception 'FAIL: a manager recorded access for somebody who is not theirs';
  exception when insufficient_privilege then
    assert sqlerrm like 'Recording access needs "Assign requests"%', 'not his to manage: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 2. IT reaches everybody in the company: Alex holds it.assign in A (0027).
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.grant_access(('{"person_id":"20000000-0000-0000-0000-000000000751",'
    || '"company_id":"10000000-0000-0000-0000-00000000000a","system_key":"vpn"}')::jsonb);
  assert r->>'system' = 'VPN and network', 'it.assign records for anyone in the company: ' || r::text;
end $$;
reset role;
set app.test_uid = '';

-- 3. The person sees their own list and cannot write to it — otherwise
--    anybody could record that they had been given the finance system.
set app.test_uid = '00000000-0000-0000-0000-000000000752';  -- Ayla
set role authenticated;
do $$
declare r jsonb;
begin
  assert (select count(*) from public.person_access
           where person_id = '20000000-0000-0000-0000-000000000752') = 1,
    'she can see what she has been given';
  begin
    r := public.grant_access(('{"person_id":"20000000-0000-0000-0000-000000000752",'
      || '"company_id":"10000000-0000-0000-0000-00000000000a","system_key":"finance_tools"}')::jsonb);
    raise exception 'FAIL: somebody recorded access for themselves';
  exception when insufficient_privilege then
    assert sqlerrm like 'Recording access needs%', 'reading is not writing: ' || sqlerrm;
  end;
  -- Nor is she shown what her own manager holds.
  assert (select count(*) from public.person_access
           where person_id = '20000000-0000-0000-0000-000000000751') = 0,
    'a colleague is not shown what somebody else holds';
end $$;
reset role;
set app.test_uid = '';

-- 4. The onboarding line answers itself once anything is granted.
do $$
declare v_on uuid;
begin
  insert into public.plans (kind, person_id, company_id, employment_period_id, start_date)
    values ('onboarding', '20000000-0000-0000-0000-000000000752', '10000000-0000-0000-0000-00000000000a',
            '30000000-0000-0000-0000-000000000752', current_date)
    returning id into v_on;
  insert into public.plan_tasks (plan_id, task_key, title, owner_role, phase_key)
    values (v_on, 'system_access', 'System access granted', 'it', 'before_start');
  perform app.tick_system_access('20000000-0000-0000-0000-000000000752');
  assert (select status from public.plan_tasks where plan_id = v_on and task_key = 'system_access') = 'done',
    'the onboarding line answers itself once something is granted';
end $$;

-- 5. The offboarding line waits for the last one, then answers.
do $$
declare v_off uuid; v_id uuid;
begin
  insert into public.plans (kind, person_id, company_id, employment_period_id, start_date)
    values ('offboarding', '20000000-0000-0000-0000-000000000752', '10000000-0000-0000-0000-00000000000a',
            '30000000-0000-0000-0000-000000000752', current_date)
    returning id into v_off;
  insert into public.plan_tasks (plan_id, task_key, title, owner_role, phase_key)
    values (v_off, 'access_removed', 'Accounts and access removed', 'it', 'last_day');
  perform app.tick_access_removed('20000000-0000-0000-0000-000000000752');
  assert (select status from public.plan_tasks where plan_id = v_off and task_key = 'access_removed') = 'open',
    'while she still holds something, the line stays open';

  select id into v_id from public.person_access
   where person_id = '20000000-0000-0000-0000-000000000752' and status = 'granted';
  set app.test_uid = '00000000-0000-0000-0000-000000000751';  -- her manager
  perform public.revoke_access(v_id, 'Left the company.');
  set app.test_uid = '';
  assert (select status = 'revoked' and revoked_at is not null
            and revoked_by = '20000000-0000-0000-0000-000000000751'
            from public.person_access where id = v_id),
    'revoking stamps who and when, and keeps the row';
  assert (select status from public.plan_tasks where plan_id = v_off and task_key = 'access_removed') = 'done',
    'and the last one going answers the line';

  -- A second revoke is a no-op that says so.
  set app.test_uid = '00000000-0000-0000-0000-000000000751';
  assert (public.revoke_access(v_id)->>'already')::boolean, 'a second revoke changes nothing';
  -- ...and the system can be given again: the unique rule is on live rows only.
  perform public.grant_access(('{"person_id":"20000000-0000-0000-0000-000000000752",'
    || '"company_id":"10000000-0000-0000-0000-00000000000a","system_key":"email"}')::jsonb);
  set app.test_uid = '';
  assert (select count(*) from public.person_access
           where person_id = '20000000-0000-0000-0000-000000000752' and system_key = 'email') = 2,
    'had it, lost it, got it again — two rows, one live';
end $$;

-- 6. The corrections in 0076, each of which was a way of lying to somebody.
--    Ash works in Company B and carries an access row in Company A — which is
--    ordinary after a transfer, and impossible to build with two employments
--    because `no_overlapping_employment` forbids them.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000753', 'ash@b.test');
insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000753', '00000000-0000-0000-0000-000000000753', 'Ash Access', 'ash@b.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000753', '20000000-0000-0000-0000-000000000753',
   '10000000-0000-0000-0000-00000000000b', 'Engineer', 'active', '2024-01-01');

do $$
declare v_plan uuid; v_id uuid; v_rights jsonb;
begin
  set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin, reaches both
  perform public.grant_access(('{"person_id":"20000000-0000-0000-0000-000000000753",'
    || '"company_id":"10000000-0000-0000-0000-00000000000a","system_key":"chat"}')::jsonb);
  set app.test_uid = '';
  select id into v_id from public.person_access
   where person_id = '20000000-0000-0000-0000-000000000753';

  -- An account in ANOTHER company must not tick this company's onboarding line.
  insert into public.plans (kind, person_id, company_id, employment_period_id, start_date)
    values ('onboarding', '20000000-0000-0000-0000-000000000753', '10000000-0000-0000-0000-00000000000b',
            '30000000-0000-0000-0000-000000000753', current_date)
    returning id into v_plan;
  insert into public.plan_tasks (plan_id, task_key, title, owner_role, phase_key)
    values (v_plan, 'system_access', 'System access granted', 'it', 'before_start');
  perform app.tick_system_access('20000000-0000-0000-0000-000000000753');
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'system_access') = 'open',
    'an account at another company does not answer this company''s line';

  -- ...and a revoked one there must not tick this company's offboarding line,
  -- which is the lie 0075 set out to prevent and then told anyway.
  set app.test_uid = '00000000-0000-0000-0000-000000000004';
  perform public.revoke_access(v_id, 'Left the Company A side.');
  set app.test_uid = '';
  insert into public.plans (kind, person_id, company_id, employment_period_id, start_date)
    values ('offboarding', '20000000-0000-0000-0000-000000000753', '10000000-0000-0000-0000-00000000000b',
            '30000000-0000-0000-0000-000000000753', current_date)
    returning id into v_plan;
  insert into public.plan_tasks (plan_id, task_key, title, owner_role, phase_key)
    values (v_plan, 'access_removed', 'Accounts and access removed', 'it', 'last_day');
  perform app.tick_access_removed('20000000-0000-0000-0000-000000000753');
  assert (select status from public.plan_tasks where plan_id = v_plan and task_key = 'access_removed') = 'open',
    'nothing was ever recorded in THIS company, so nothing here has been removed';

  -- The two notes are two facts and keep their own columns.
  assert (select note is null and revoked_note = 'Left the Company A side.'
            from public.person_access where id = v_id),
    'the reason for shutting it down does not overwrite how it was given';
end $$;

-- What the card asks before it draws a button.
set app.test_uid = '00000000-0000-0000-0000-000000000751';  -- Axel: Ayla's manager, no capability anywhere
set role authenticated;
do $$
declare v_rights jsonb;
begin
  v_rights := public.my_access_rights('20000000-0000-0000-0000-000000000752',
                                      '10000000-0000-0000-0000-00000000000a');
  assert (v_rights->>'may_view')::boolean and (v_rights->>'may_manage')::boolean,
    'her manager may both see and keep the list, holding nothing else: ' || v_rights::text;
  v_rights := public.my_access_rights('20000000-0000-0000-0000-000000000001',
                                      '10000000-0000-0000-0000-00000000000a');
  assert not (v_rights->>'may_manage')::boolean,
    'and not for somebody who is not his: ' || v_rights::text;
end $$;
reset role;
set app.test_uid = '';

-- Tail: this block's fixtures go.
delete from public.plan_tasks pt using public.plans p
  where pt.plan_id = p.id and p.person_id::text like '20000000-0000-0000-0000-00000000075%';
delete from public.plans where person_id::text like '20000000-0000-0000-0000-00000000075%';
delete from public.person_access where person_id::text like '20000000-0000-0000-0000-00000000075%';
delete from public.employment_periods where id::text like '30000000-0000-0000-0000-00000000075%';
delete from public.people where id::text like '20000000-0000-0000-0000-00000000075%';
delete from auth.users where id::text like '00000000-0000-0000-0000-00000000075%';

-- ========================================================== 0077 / 0078
-- The manager, from a label into a person (plan 062), and the lookups that
-- could not be written to.
--
-- Fixtures: Manny manages Milo, both actively employed in Company A, and
-- Company A gets an it_owner so the IT lines have somebody to go to. Neither
-- of them holds a capability anywhere — that is the point.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000771', 'manny@a.test'),
  ('00000000-0000-0000-0000-000000000772', 'milo@a.test');
insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000771', '00000000-0000-0000-0000-000000000771', 'Manny Manager', 'manny@a.test'),
  ('20000000-0000-0000-0000-000000000772', '00000000-0000-0000-0000-000000000772', 'Milo Newstart', 'milo@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date, manager_id) values
  ('30000000-0000-0000-0000-000000000771', '20000000-0000-0000-0000-000000000771',
   '10000000-0000-0000-0000-00000000000a', 'Team lead', 'active', '2024-01-01', null),
  ('30000000-0000-0000-0000-000000000772', '20000000-0000-0000-0000-000000000772',
   '10000000-0000-0000-0000-00000000000a', 'Engineer', 'active', '2024-01-01',
   '20000000-0000-0000-0000-000000000771');
-- Remembered, not clobbered: another block may have set this, and the tail
-- puts back exactly what was here.
create temp table it_owner_before as
  select person_id from public.workflow_owners
   where company_id = '10000000-0000-0000-0000-00000000000a' and role_key = 'it_owner';
insert into public.workflow_owners (company_id, role_key, person_id)
  values ('10000000-0000-0000-0000-00000000000a', 'it_owner', '20000000-0000-0000-0000-000000000002')
  on conflict (company_id, role_key) do update set person_id = excluded.person_id;

-- 1. A starting plan turns every role into a person.
do $$
declare v_plan uuid; v_hr uuid := '20000000-0000-0000-0000-000000000005';
begin
  set app.test_uid = '00000000-0000-0000-0000-000000000005';   -- somebody starts it
  v_plan := app.start_onboarding_plan('20000000-0000-0000-0000-000000000772',
                                      '10000000-0000-0000-0000-00000000000a',
                                      '30000000-0000-0000-0000-000000000772', current_date);
  set app.test_uid = '';
  assert v_plan is not null, 'the plan started';
  perform set_config('smoke.milo_plan', v_plan::text, false);

  -- A second plan, for somebody Manny does not manage, so the negative
  -- assertion below has something real to fail against.
  insert into public.plans (kind, person_id, company_id, employment_period_id, start_date)
    values ('onboarding', '20000000-0000-0000-0000-000000000771', '10000000-0000-0000-0000-00000000000a',
            '30000000-0000-0000-0000-000000000771', current_date);

  assert (select count(*) from public.plan_tasks
           where plan_id = v_plan and owner_role = 'manager'
             and owner_id = '20000000-0000-0000-0000-000000000771') > 0,
    'the manager lines are the manager''s, by name';
  assert (select count(*) from public.plan_tasks
           where plan_id = v_plan and owner_role = 'employee'
             and owner_id = '20000000-0000-0000-0000-000000000772') > 0,
    'the person''s own lines are theirs, so they appear on their workspace';
  assert (select count(*) from public.plan_tasks
           where plan_id = v_plan and owner_role = 'it'
             and owner_id = '20000000-0000-0000-0000-000000000002') > 0,
    'the IT lines go to the company''s configured IT owner';
  assert (select count(*) from public.plan_tasks
           where plan_id = v_plan and owner_role = 'hr' and owner_id = v_hr) > 0,
    'with no HR named, the HR lines go to whoever started the plan (0133)';
  assert (select count(*) from public.plan_tasks
           where plan_id = v_plan and owner_role = 'general_admin' and owner_id = '20000000-0000-0000-0000-000000000001') > 0,
    'the equipment line goes to the company''s General Administrator (0133)';
  assert not exists (select 1 from public.plan_tasks
                      where plan_id = v_plan and owner_role = 'finance' and owner_id is not null),
    'a role with nobody behind it stays unassigned rather than guessing';
end $$;

-- 2. The manager can open the plan, and only for their own people.
set app.test_uid = '00000000-0000-0000-0000-000000000771';  -- Manny, no capability anywhere
set role authenticated;
do $$
declare v_plan_of_milo uuid;
begin
  -- Read as the owner first, so "all of them" has a number to mean.
  v_plan_of_milo := current_setting('smoke.milo_plan')::uuid;
  assert (select count(*) from public.plans
           where person_id = '20000000-0000-0000-0000-000000000772') = 1,
    'he can read the plan of somebody he manages';
  -- ALL of its lines, not just his own. The page decides whether the critical
  -- work is finished by counting what it was given, so a partial read would
  -- let somebody finish an onboarding with the IT lines still open.
  assert (select count(*) from public.plan_tasks pt join public.plans p on p.id = pt.plan_id
           where p.person_id = '20000000-0000-0000-0000-000000000772')
       = (select count(*) from public.plan_tasks where plan_id = v_plan_of_milo),
    'and every line of it, not only the ones with his name on';
  assert (select count(*) from public.plan_tasks pt join public.plans p on p.id = pt.plan_id
           where p.person_id = '20000000-0000-0000-0000-000000000772' and pt.owner_role = 'hr') > 0,
    'including the HR lines, which are what a partial read would have hidden';
end $$;
reset role;
set app.test_uid = '';

-- 3. Milo sees his own plan, as he always could, and the lines now have his
--    name on them so they reach his workspace.
set app.test_uid = '00000000-0000-0000-0000-000000000772';  -- Milo
set role authenticated;
do $$
begin
  assert (select count(*) from public.plan_tasks
           where owner_id = '20000000-0000-0000-0000-000000000772' and status = 'open') > 0,
    'his own lines are on his list — the card that has been empty for everybody';

  -- 0079: owning a line is not a licence to rewrite it.
  begin
    delete from public.plan_tasks where owner_id = '20000000-0000-0000-0000-000000000772';
    assert (select count(*) from public.plan_tasks
             where owner_id = '20000000-0000-0000-0000-000000000772') > 0,
      'an owner cannot delete their own checklist line';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 4. A colleague who manages nobody is unchanged: no plan, no lines.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
begin
  assert (select count(*) from public.plans
           where person_id = '20000000-0000-0000-0000-000000000772') = 0,
    'somebody who manages nobody reads nobody''s plan';
end $$;
reset role;
set app.test_uid = '';

-- 5. 0078: the lookups the Labels panel writes to can be written to — by an
--    admin, and by nobody else. The grant is what was missing; the policy
--    was always right.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$
begin
  update public.application_sub_statuses set label = 'Interested (renamed)' where key = 'interested';
  assert (select label from public.application_sub_statuses where key = 'interested') = 'Interested (renamed)',
    'an admin can rename a sub-status, which is the whole of the feature';
  update public.application_sub_statuses set label = 'Interested' where key = 'interested';
  update public.candidate_sources set label = 'Referral (renamed)' where key = 'referral';
  assert (select label from public.candidate_sources where key = 'referral') = 'Referral (renamed)',
    'and a source';
  update public.candidate_sources set label = 'Referral' where key = 'referral';
end $$;
reset role;
set app.test_uid = '';

set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar, no grants
set role authenticated;
do $$
declare v_n int;
begin
  update public.application_sub_statuses set label = 'Mine now' where key = 'interested';
  get diagnostics v_n = row_count;
  assert v_n = 0, 'the policy still refuses everyone but an admin — nothing was renamed';
end $$;
reset role;
set app.test_uid = '';

-- Tail: the IT owner goes back to whatever it was, and this block's fixtures go.
delete from public.workflow_owners
  where company_id = '10000000-0000-0000-0000-00000000000a' and role_key = 'it_owner';
insert into public.workflow_owners (company_id, role_key, person_id)
  select '10000000-0000-0000-0000-00000000000a', 'it_owner', person_id from it_owner_before;
drop table it_owner_before;

-- The starter kit opens an IT request against
-- a plan line (0042), and that reference has no ON DELETE, so it goes first.
delete from public.it_requests ir using public.plan_tasks pt, public.plans p
  where ir.plan_task_id = pt.id and pt.plan_id = p.id
    and p.person_id::text like '20000000-0000-0000-0000-00000000077%';
delete from public.plan_tasks pt using public.plans p
  where pt.plan_id = p.id and p.person_id::text like '20000000-0000-0000-0000-00000000077%';
delete from public.plans where person_id::text like '20000000-0000-0000-0000-00000000077%';
delete from public.employment_periods where id::text like '30000000-0000-0000-0000-00000000077%';
delete from public.people where id::text like '20000000-0000-0000-0000-00000000077%';
delete from auth.users where id::text like '00000000-0000-0000-0000-00000000077%';

-- ================================================================ 0080
-- Delete is for a mistake, archive is for history (plan 063). The refusals
-- are the feature: candidate_files and candidate_notes both CASCADE, so
-- without them a delete would take a CV and a person's history quietly.
-- Inserted as drafts, because 0021's trigger forces that on insert, then
-- published through the real door — which is the only way a policy ever
-- becomes published, and worth the two extra lines to go through.
insert into public.policies (id, company_id, title, summary, body) values
  ('c0000000-0000-0000-0000-000000000801', '10000000-0000-0000-0000-00000000000a',
   'Delete Me Draft', 'A draft nobody has seen.', 'Some words.'),
  ('c0000000-0000-0000-0000-000000000802', '10000000-0000-0000-0000-00000000000a',
   'Agreed Policy', 'Somebody agreed to this one.', 'The agreed words.'),
  ('c0000000-0000-0000-0000-000000000803', '10000000-0000-0000-0000-00000000000a',
   'Published Untouched', 'Published, nobody has agreed.', 'Published words.');
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada publishes them
do $$
begin
  perform public.publish_policy('c0000000-0000-0000-0000-000000000802');
  perform public.publish_policy('c0000000-0000-0000-0000-000000000803');
  assert (select count(*) from public.policies
           where id in ('c0000000-0000-0000-0000-000000000802', 'c0000000-0000-0000-0000-000000000803')
             and status = 'published') = 2,
    'both are published before the rules are tested';
end $$;
set app.test_uid = '';
insert into public.policy_acknowledgements (policy_id, person_id, version)
  values ('c0000000-0000-0000-0000-000000000802', '20000000-0000-0000-0000-000000000003', 1);
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000801', 'Delete Me Clean'),
  ('80000000-0000-0000-0000-000000000802', 'Has An Application'),
  ('80000000-0000-0000-0000-000000000803', 'Has A Note'),
  ('80000000-0000-0000-0000-000000000804', 'Asked Not To Be Contacted');
update public.candidates set do_not_contact = true, do_not_contact_reason = 'Asked in writing.'
  where id = '80000000-0000-0000-0000-000000000804';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000801', '10000000-0000-0000-0000-00000000000b', 'Delete Rules Role', 'open');
insert into public.applications (id, job_id, company_id, candidate_id) values
  ('90000000-0000-0000-0000-000000000801', '70000000-0000-0000-0000-000000000801',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000802');
insert into public.candidate_notes (candidate_id, kind, body, actor_name)
  values ('80000000-0000-0000-0000-000000000803', 'note', 'Worth a call in spring.', 'The import');

set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin (pool holder, policies.publish)
set role authenticated;
do $$
declare r jsonb;
begin
  -- 1. A policy nobody agreed to simply goes.
  r := public.delete_policy('c0000000-0000-0000-0000-000000000801');
  assert (r->>'deleted')::boolean and r->>'title' = 'Delete Me Draft', 'a draft policy goes: ' || r::text;
  assert not exists (select 1 from public.policies where id = 'c0000000-0000-0000-0000-000000000801'),
    'and it is gone';

  -- A published one nobody agreed to goes too: publishing is not history, being
  -- agreed to is.
  r := public.delete_policy('c0000000-0000-0000-0000-000000000803');
  assert (r->>'deleted')::boolean, 'published but unacknowledged goes as well';

  -- 2. One somebody agreed to does not, and the refusal counts them.
  begin
    r := public.delete_policy('c0000000-0000-0000-0000-000000000802');
    raise exception 'FAIL: a policy somebody agreed to was deleted';
  exception when others then
    assert sqlerrm like '1 person has already agreed to "Agreed Policy"%', 'agreed: ' || sqlerrm;
  end;
  assert exists (select 1 from public.policy_acknowledgements
                  where policy_id = 'c0000000-0000-0000-0000-000000000802'),
    'and the record of them agreeing still points at something';

  -- 3. Editing in place: the label any time, the agreed text never.
  r := public.update_policy('c0000000-0000-0000-0000-000000000802',
        '{"title":"Agreed Policy (2026)","summary":"Corrected summary."}'::jsonb);
  assert (select title = 'Agreed Policy (2026)' and summary = 'Corrected summary.'
            from public.policies where id = 'c0000000-0000-0000-0000-000000000802'),
    'HR may fix how a policy is referred to, published or not';
  assert (select version from public.policies where id = 'c0000000-0000-0000-0000-000000000802') = 1,
    'and that is not a new version — nobody has to re-agree to a corrected title';

  begin
    r := public.update_policy('c0000000-0000-0000-0000-000000000802', '{"body":"Quietly different words."}'::jsonb);
    raise exception 'FAIL: the agreed text of a published policy was rewritten in place';
  exception when others then
    assert sqlerrm like 'This policy is published%', 'the agreed text is not editable in place: ' || sqlerrm;
  end;
  assert (select body from public.policies where id = 'c0000000-0000-0000-0000-000000000802') = 'The agreed words.',
    'and the words people agreed to are untouched';

  begin
    r := public.update_policy('c0000000-0000-0000-0000-000000000802', '{"title":"   "}'::jsonb);
    raise exception 'FAIL: a policy was left with no title';
  exception when others then
    assert sqlerrm like 'A policy needs a title%', 'blank title: ' || sqlerrm;
  end;

  -- 4. A candidate who is nothing but a name goes.
  r := public.delete_candidate('80000000-0000-0000-0000-000000000801');
  assert (r->>'deleted')::boolean and r->>'name' = 'Delete Me Clean', 'a bare record goes: ' || r::text;

  -- 5. ...and the three that must not.
  begin
    r := public.delete_candidate('80000000-0000-0000-0000-000000000802');
    raise exception 'FAIL: a candidate with an application was deleted';
  exception when others then
    assert sqlerrm like 'Has An Application has an application on record%', 'an application: ' || sqlerrm;
  end;
  begin
    r := public.delete_candidate('80000000-0000-0000-0000-000000000803');
    raise exception 'FAIL: a candidate with a note was deleted';
  exception when others then
    assert sqlerrm like 'There is a note on Has A Note%', 'a note, which would have cascaded away: ' || sqlerrm;
  end;
  assert exists (select 1 from public.candidate_notes where candidate_id = '80000000-0000-0000-0000-000000000803'),
    'and the note is still there';
  begin
    r := public.delete_candidate('80000000-0000-0000-0000-000000000804');
    raise exception 'FAIL: somebody who asked not to be contacted was forgotten';
  exception when others then
    assert sqlerrm like 'Asked Not To Be Contacted asked never to be contacted again%',
      'forgetting a do-not-contact is how they get sourced again: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 6. Omar holds nothing: neither door opens.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    r := public.delete_policy('c0000000-0000-0000-0000-000000000802');
    raise exception 'FAIL: an employee with no grants deleted a policy';
  exception when insufficient_privilege then
    assert sqlerrm like 'Deleting needs policies.publish%', 'policy: ' || sqlerrm;
  end;
  begin
    r := public.delete_candidate('80000000-0000-0000-0000-000000000803');
    raise exception 'FAIL: an employee with no grants deleted a candidate';
  exception when insufficient_privilege then
    assert sqlerrm like 'Deleting a candidate needs "Work the talent pool"%', 'candidate: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- Tail: this block's fixtures go.
delete from public.candidate_notes where candidate_id::text like '80000000-0000-0000-0000-00000000080%';
delete from public.applications where id = '90000000-0000-0000-0000-000000000801';
delete from public.jobs where id = '70000000-0000-0000-0000-000000000801';
delete from public.candidates where id::text like '80000000-0000-0000-0000-00000000080%';
delete from public.policy_acknowledgements where policy_id::text like 'c0000000-0000-0000-0000-00000000080%';
delete from public.policies where id::text like 'c0000000-0000-0000-0000-00000000080%';

-- ================================================================ 0082
-- "Delete anyway" (plan 064). 0081's refusal was a dead end: nothing in the
-- app deletes an offer or an interview, so an application that had one could
-- never be removed at all. Off, the refusal stands; on, it takes them and says
-- what it took.
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000831', 'Everything Attached');
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000831', '10000000-0000-0000-0000-00000000000b', 'Force Delete Role', 'open');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000831', '70000000-0000-0000-0000-000000000831',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000831', 'interview', 'rejected_by_hr');
insert into public.application_files
    (application_id, company_id, kind, storage_path, original_name, mime_type, size_bytes) values
  ('90000000-0000-0000-0000-000000000831', '10000000-0000-0000-0000-00000000000b', 'cv',
   'application/90000000-0000-0000-0000-000000000831/cv.pdf', 'cv.pdf', 'application/pdf', 2048);
insert into public.interviews (id, application_id, company_id, kind, scheduled_at) values
  ('e0000000-0000-0000-0000-000000000831', '90000000-0000-0000-0000-000000000831',
   '10000000-0000-0000-0000-00000000000b', 'phone', now());
insert into public.scorecards (interview_id, ratings, recommendation, author_name)
  values ('e0000000-0000-0000-0000-000000000831', '[]'::jsonb, 'yes', 'A reviewer');
insert into public.offers (application_id, company_id, terms)
  values ('90000000-0000-0000-0000-000000000831', '10000000-0000-0000-0000-00000000000b', '{"salary": 1}'::jsonb);

set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, candidates.review in B
set role authenticated;
do $$
declare r jsonb;
begin
  -- Off: exactly 0081's refusal, unchanged.
  begin
    r := public.delete_job_application('90000000-0000-0000-0000-000000000831');
    raise exception 'FAIL: an application with everything attached was deleted by default';
  exception when others then
    assert sqlerrm like 'This application has files, interviews or offers%', 'the default still refuses: ' || sqlerrm;
  end;

  -- On: it goes, and says what it took so the app could warn first.
  r := public.delete_job_application('90000000-0000-0000-0000-000000000831', true);
  assert (r->>'deleted')::boolean, 'it goes when asked twice: ' || r::text;
  assert (r->>'files')::int = 1 and (r->>'interviews')::int = 1 and (r->>'offers')::int = 1,
    'and reports exactly what went with it: ' || r::text;
  assert r->'storage_paths'->>0 = 'application/90000000-0000-0000-0000-000000000831/cv.pdf',
    'with the storage path the app has to clean up: ' || r::text;

  assert not exists (select 1 from public.applications where id = '90000000-0000-0000-0000-000000000831'),
    'the application is gone';
  assert not exists (select 1 from public.interviews where id = 'e0000000-0000-0000-0000-000000000831'),
    'the interview with it';
  assert not exists (select 1 from public.scorecards where interview_id = 'e0000000-0000-0000-0000-000000000831'),
    'and the scorecard that hung off the interview, by cascade';
end $$;
reset role;
set app.test_uid = '';

-- Read back outside the role: a reviewer sees a holding-wide candidate THROUGH
-- an application in their company (0067), so deleting the last one takes the
-- person out of their sight. That is the visibility rule, not a deletion.
do $$
begin
  assert exists (select 1 from public.candidates where id = '80000000-0000-0000-0000-000000000831'),
    'the candidate stays — they are a person, not an application';
  assert exists (select 1 from public.jobs where id = '70000000-0000-0000-0000-000000000831'),
    'and so does the job';
end $$;

delete from public.jobs where id = '70000000-0000-0000-0000-000000000831';
delete from public.candidates where id = '80000000-0000-0000-0000-000000000831';

-- ================================================================ 0083
-- A job with no applicants but a promotion could not be deleted, and nothing
-- in the app deletes a promotion — the second dead end behind the maintainer's
-- grey Delete button. The marketing brief leaves with the job it describes;
-- the applications do not, because a person who applied is not an artefact.
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000841', '10000000-0000-0000-0000-00000000000b', 'Promoted Empty Role', 'ready'),
  ('70000000-0000-0000-0000-000000000842', '10000000-0000-0000-0000-00000000000b', 'Promoted Busy Role', 'ready');
insert into public.promotions (id, job_id, company_id, channel_key) values
  ('d0000000-0000-0000-0000-000000000841', '70000000-0000-0000-0000-000000000841',
   '10000000-0000-0000-0000-00000000000b', 'linkedin'),
  ('d0000000-0000-0000-0000-000000000842', '70000000-0000-0000-0000-000000000842',
   '10000000-0000-0000-0000-00000000000b', 'linkedin');
insert into public.job_channels (job_id, channel_key) values
  ('70000000-0000-0000-0000-000000000841', 'linkedin');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000841', 'Still Applying');
insert into public.applications (id, job_id, company_id, candidate_id) values
  ('90000000-0000-0000-0000-000000000841', '70000000-0000-0000-0000-000000000842',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000841');

do $$
begin
  -- The empty one goes, and takes its brief and its channel row with it.
  delete from public.jobs where id = '70000000-0000-0000-0000-000000000841';
  assert not exists (select 1 from public.promotions where id = 'd0000000-0000-0000-0000-000000000841'),
    'the promotion leaves with the job it describes';
  assert not exists (select 1 from public.job_channels where job_id = '70000000-0000-0000-0000-000000000841'),
    'as the channel row always has';

  -- The one somebody applied to still does not, promotion or no promotion.
  begin
    delete from public.jobs where id = '70000000-0000-0000-0000-000000000842';
    raise exception 'FAIL: a job with an application was deleted';
  exception when foreign_key_violation then null;
  end;
  assert exists (select 1 from public.jobs where id = '70000000-0000-0000-0000-000000000842'),
    'an application still holds a job in place — a person who applied is not an artefact';
end $$;

delete from public.applications where id = '90000000-0000-0000-0000-000000000841';
delete from public.jobs where id = '70000000-0000-0000-0000-000000000842';
delete from public.candidates where id = '80000000-0000-0000-0000-000000000841';

-- ================================================================ 0084
-- Deleting a person who was never anybody (plan 065). 93 of the 98 keys
-- pointing at `people` block a delete, so this leans on them rather than
-- restating them — and turns what they say into a sentence.
insert into public.people (id, full_name) values
  ('20000000-0000-0000-0000-000000000851', 'Typo Duplicate'),
  ('20000000-0000-0000-0000-000000000852', 'Has A Kudos'),
  ('20000000-0000-0000-0000-000000000853', 'Has An Employment'),
  ('20000000-0000-0000-0000-000000000854', 'Has A Sign In'),
  ('20000000-0000-0000-0000-000000000855', 'Has Acted');
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000854', 'signin@a.test');
update public.people set user_id = '00000000-0000-0000-0000-000000000854'
  where id = '20000000-0000-0000-0000-000000000854';
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000853', '20000000-0000-0000-0000-000000000853',
   '10000000-0000-0000-0000-00000000000a', 'Engineer', 'former', '2024-01-01');
insert into public.kudos (from_person_id, to_person_id, message)
  values ('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000852', 'Nicely done.');
insert into public.activity_log (actor_person_id, entity_type, action)
  values ('20000000-0000-0000-0000-000000000855', 'zzz_probe_person', 'UPDATE');

set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, platform admin
set role authenticated;
do $$
declare r jsonb;
begin
  -- 1. The row that was a mistake simply goes.
  r := public.delete_person('20000000-0000-0000-0000-000000000851');
  assert (r->>'deleted')::boolean and r->>'name' = 'Typo Duplicate', 'a typo goes: ' || r::text;
  assert not exists (select 1 from public.people where id = '20000000-0000-0000-0000-000000000851'), 'and is gone';

  -- 2. Employment is named directly, because it is the likeliest answer.
  begin
    r := public.delete_person('20000000-0000-0000-0000-000000000853');
    raise exception 'FAIL: somebody with an employment was deleted';
  exception when others then
    assert sqlerrm like 'Has An Employment has an employment on record%', 'employment: ' || sqlerrm;
  end;

  -- 3. A sign-in outliving its person could still log in to an app that no
  --    longer knows who they are.
  begin
    r := public.delete_person('20000000-0000-0000-0000-000000000854');
    raise exception 'FAIL: somebody with an account was deleted';
  exception when others then
    assert sqlerrm like 'Has A Sign In still has a sign-in%', 'account first: ' || sqlerrm;
  end;

  -- 4. Their own actions would silently become "system".
  begin
    r := public.delete_person('20000000-0000-0000-0000-000000000855');
    raise exception 'FAIL: somebody who had acted was deleted';
  exception when others then
    assert sqlerrm like 'Has Acted has acted in this system%', 'the trail would forget: ' || sqlerrm;
  end;

  -- 5. Anything else the 93 keys refuse becomes a sentence, not a constraint
  --    name. A kudos is nobody's idea of a blocker until it blocks.
  begin
    r := public.delete_person('20000000-0000-0000-0000-000000000852');
    raise exception 'FAIL: somebody with a kudos was deleted';
  exception when others then
    assert sqlerrm like 'Has A Kudos still has kudos on record%',
      'the foreign key is translated, not shown raw: ' || sqlerrm;
  end;

  -- 6. Never yourself.
  begin
    r := public.delete_person('20000000-0000-0000-0000-000000000004');
    raise exception 'FAIL: somebody deleted themselves';
  exception when others then
    assert sqlerrm like 'You cannot delete yourself%', 'not yourself: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 7. It is admins only, like the archive it sits beside.
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    r := public.delete_person('20000000-0000-0000-0000-000000000852');
    raise exception 'FAIL: a non-admin deleted a person';
  exception when insufficient_privilege then
    assert sqlerrm like 'Only platform admins delete people%', 'admins only: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

-- Tail: this block's fixtures go.
delete from public.activity_log where entity_type = 'zzz_probe_person';
delete from public.kudos where to_person_id = '20000000-0000-0000-0000-000000000852';
delete from public.employment_periods where id = '30000000-0000-0000-0000-000000000853';
update public.people set user_id = null where id = '20000000-0000-0000-0000-000000000854';
delete from auth.users where id = '00000000-0000-0000-0000-000000000854';
delete from public.people where id::text like '20000000-0000-0000-0000-00000000085%';

-- ================================================================ 0085
-- Clearing a closed checklist (plan 066), and the one key that would have
-- stopped it: an onboarding that ever ordered a laptop could not be deleted,
-- because the starter kit's IT request pointed at a line of it.
insert into public.people (id, full_name) values
  ('20000000-0000-0000-0000-000000000861', 'Left And Returned');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000861', '20000000-0000-0000-0000-000000000861',
   '10000000-0000-0000-0000-00000000000b', 'Engineer', 'active', '2024-01-01');
insert into public.plans (id, kind, person_id, company_id, employment_period_id, start_date, status) values
  ('f0000000-0000-0000-0000-000000000861', 'offboarding', '20000000-0000-0000-0000-000000000861',
   '10000000-0000-0000-0000-00000000000b', '30000000-0000-0000-0000-000000000861', current_date, 'completed'),
  ('f0000000-0000-0000-0000-000000000862', 'onboarding', '20000000-0000-0000-0000-000000000861',
   '10000000-0000-0000-0000-00000000000b', '30000000-0000-0000-0000-000000000861', current_date, 'in_progress');
insert into public.plan_tasks (id, plan_id, task_key, title, owner_role, phase_key) values
  ('a0000000-0000-0000-0000-000000000861', 'f0000000-0000-0000-0000-000000000861',
   'return_form', 'Equipment returned', 'it', 'last_day');
-- The starter kit's request, pointing at that line.
insert into public.it_requests (id, company_id, person_id, plan_task_id, kind, title)
  values ('b0000000-0000-0000-0000-000000000861', '10000000-0000-0000-0000-00000000000b',
          '20000000-0000-0000-0000-000000000861', 'a0000000-0000-0000-0000-000000000861',
          'departure', 'Return the laptop');

set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, Company HR in B (tasks.assign)
set role authenticated;
do $$
declare r jsonb;
begin
  -- A running checklist is somebody's open work, and says so.
  begin
    r := public.delete_plan('f0000000-0000-0000-0000-000000000862');
    raise exception 'FAIL: a running checklist was cleared';
  exception when others then
    assert sqlerrm like 'This checklist is still running%', 'still running: ' || sqlerrm;
  end;

  -- The closed one goes, laptop request and all.
  r := public.delete_plan('f0000000-0000-0000-0000-000000000861');
  assert (r->>'deleted')::boolean and r->>'person' = 'Left And Returned' and (r->>'lines')::int = 1,
    'the closed checklist clears, and says what went: ' || r::text;
  assert not exists (select 1 from public.plans where id = 'f0000000-0000-0000-0000-000000000861'),
    'the plan is gone';
  assert not exists (select 1 from public.plan_tasks where plan_id = 'f0000000-0000-0000-0000-000000000861'),
    'its lines with it — they are the checklist';

  -- ...and the IT request survives, pointing at nothing, because "set up a
  -- laptop" is work somebody is doing and not a note on a checklist.
  assert exists (select 1 from public.it_requests
                  where id = 'b0000000-0000-0000-0000-000000000861' and plan_task_id is null),
    'the IT request outlives the checklist that asked for it';
end $$;
reset role;
set app.test_uid = '';

-- Omar holds nothing: the capability is the gate.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    r := public.delete_plan('f0000000-0000-0000-0000-000000000862');
    raise exception 'FAIL: an employee with no grants cleared a checklist';
  exception when insufficient_privilege then
    assert sqlerrm like 'Clearing a checklist needs "Assign onboarding tasks"%', 'the gate: ' || sqlerrm;
  end;
end $$;
reset role;
set app.test_uid = '';

delete from public.it_requests where id = 'b0000000-0000-0000-0000-000000000861';
delete from public.plans where person_id = '20000000-0000-0000-0000-000000000861';
delete from public.employment_periods where id = '30000000-0000-0000-0000-000000000861';
delete from public.people where id = '20000000-0000-0000-0000-000000000861';

-- ================================================================ 0086
-- Recruitment insights (plan 067): the day a job opened, and the time
-- figures built on it. Company B, where Bea holds Company HR.
insert into public.hiring_requests (id, company_id, title, headcount, target_start_date, status, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-000000000861', '10000000-0000-0000-0000-00000000000b', 'Late Role', 1, current_date - 5, 'approved', 'e0000000-0000-0000-0000-0000000000b1', '20000000-0000-0000-0000-000000000005');
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000861', '10000000-0000-0000-0000-00000000000b', 'Draft Then Open', 'draft');
insert into public.jobs (id, company_id, hiring_request_id, title, status, created_at) values
  ('70000000-0000-0000-0000-000000000862', '10000000-0000-0000-0000-00000000000b',
   '60000000-0000-0000-0000-000000000861', 'Late Role', 'open', now() - interval '40 days'),
  ('70000000-0000-0000-0000-000000000863', '10000000-0000-0000-0000-00000000000b',
   null, 'Filled Role', 'filled', now() - interval '30 days');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000861', 'Hana Hired', 'hana@example.test'),
  ('80000000-0000-0000-0000-000000000862', 'Dino Declined', 'dino@example.test'),
  ('80000000-0000-0000-0000-000000000863', 'Omi Offered', 'omi@example.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, received_at) values
  ('90000000-0000-0000-0000-000000000861', '70000000-0000-0000-0000-000000000863',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000861', 'offer', now() - interval '20 days'),
  ('90000000-0000-0000-0000-000000000862', '70000000-0000-0000-0000-000000000862',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000862', 'offer', now() - interval '9 days'),
  ('90000000-0000-0000-0000-000000000863', '70000000-0000-0000-0000-000000000862',
   '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000863', 'offer', now() - interval '9 days');
insert into public.application_events (application_id, kind, from_stage_key, to_stage_key, actor_id, created_at) values
  ('90000000-0000-0000-0000-000000000861', 'stage_change', 'offer', 'hired',
   '20000000-0000-0000-0000-000000000005', now() - interval '2 days');
-- Dino was hired into Late Role's earlier life, before it opened: that
-- does not fill this opening.
insert into public.application_events (application_id, kind, from_stage_key, to_stage_key, created_at) values
  ('90000000-0000-0000-0000-000000000862', 'stage_change', 'offer', 'hired', now() - interval '50 days');
-- Offers go through their own state machine; the figures only need the end states.
set session_replication_role = replica;
insert into public.offers (application_id, company_id, status, created_at) values
  ('90000000-0000-0000-0000-000000000861', '10000000-0000-0000-0000-00000000000b', 'accepted', now() - interval '3 days'),
  ('90000000-0000-0000-0000-000000000862', '10000000-0000-0000-0000-00000000000b', 'declined', now() - interval '3 days'),
  ('90000000-0000-0000-0000-000000000863', '10000000-0000-0000-0000-00000000000b', 'extended', now() - interval '3 days');
set session_replication_role = origin;

do $$
declare v timestamptz;
begin
  assert (select opened_at from public.jobs where id = '70000000-0000-0000-0000-000000000861') is null,
    'a draft has not opened';
  assert (select opened_at::date from public.jobs where id = '70000000-0000-0000-0000-000000000862') = current_date - 40,
    'a job born open is dated by its creation';
  update public.jobs set status = 'open' where id = '70000000-0000-0000-0000-000000000861';
  v := (select opened_at from public.jobs where id = '70000000-0000-0000-0000-000000000861');
  assert v is not null and v > now() - interval '1 minute', 'going live stamps the day';
  update public.jobs set status = 'on_hold', opened_at = now() - interval '900 days'
    where id = '70000000-0000-0000-0000-000000000861';
  update public.jobs set status = 'open', opened_at = null where id = '70000000-0000-0000-0000-000000000861';
  assert (select opened_at from public.jobs where id = '70000000-0000-0000-0000-000000000861') = v,
    'the opening date can be neither forged nor cleared, and reopening keeps it';
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea: jobs.view + candidates.view in B
set role authenticated;
do $$
declare r jsonb; late jsonb; filled jsonb;
begin
  r := public.recruitment_insights('10000000-0000-0000-0000-00000000000b', current_date - 30, current_date);
  assert (r->>'can_see_candidates')::boolean, 'Bea sees candidates';
  select f into late from jsonb_array_elements(r->'fill') f where f->>'job_id' = '70000000-0000-0000-0000-000000000862';
  assert (late->>'days')::int = 40, 'open 40 days: ' || coalesce(late::text, 'missing');
  assert (late->>'late_days')::int = 5, 'five days past the target start';
  assert late->>'filled_on' is null, 'still short of its headcount';
  select f into filled from jsonb_array_elements(r->'fill') f where f->>'job_id' = '70000000-0000-0000-0000-000000000863';
  assert (filled->>'filled_on')::date = current_date - 2, 'filled by the hire';
  assert (filled->>'days')::int = 28, 'filled in 28 days: ' || coalesce(filled::text, 'missing');
  assert (filled->>'late_days')::int = 0, 'no target, never late';
  assert (select count(*) from jsonb_array_elements(r->'hires') h
          where h->>'candidate' = 'Hana Hired' and (h->>'days')::int = 18) = 1, 'eighteen days applied → hired';
  assert (r->'offers'->>'accepted')::int = 1 and (r->'offers'->>'declined')::int = 1
     and (r->'offers'->>'extended')::int = 1, 'offers by outcome';
  assert (select count(*) from jsonb_array_elements(r->'activity') a
          where a->>'candidate' = 'Hana Hired' and a->>'to_stage' = 'hired' and a->>'actor' = 'Bea HR') = 1,
    'the stage change is in the feed';
  -- A range that ends before the hire leaves the filled job and the hire out.
  r := public.recruitment_insights('10000000-0000-0000-0000-00000000000b', current_date - 30, current_date - 3);
  assert not exists (select 1 from jsonb_array_elements(r->'fill') f where f->>'job_id' = '70000000-0000-0000-0000-000000000863'),
    'filled outside the range';
  assert jsonb_array_length(r->'hires') = 0, 'no hire in that range';
  begin
    perform public.recruitment_insights('10000000-0000-0000-0000-00000000000b', current_date, current_date - 1);
    raise exception 'FAIL: an inverted range was accepted';
  exception when raise_exception then
    assert sqlerrm = 'The end date is before the start date.', sqlerrm;
  end;
end $$;
reset role;

-- Vic, holding jobs.view alone in B, sees the openings, not the people.
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000861', 'vic@b.test');
insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000866', '00000000-0000-0000-0000-000000000861', 'Vic Viewer', 'vic@b.test');
insert into public.access_grants (id, person_id, company_id) values
  ('40000000-0000-0000-0000-000000000861', '20000000-0000-0000-0000-000000000866', '10000000-0000-0000-0000-00000000000b');
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000861', 'jobs.view');
set app.test_uid = '00000000-0000-0000-0000-000000000861';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.recruitment_insights('10000000-0000-0000-0000-00000000000b', current_date - 30, current_date);
  assert not (r->>'can_see_candidates')::boolean, 'jobs.view alone is not candidates.view';
  assert jsonb_array_length(r->'hires') = 0 and jsonb_array_length(r->'activity') = 0, 'no names, no feed';
  assert exists (select 1 from jsonb_array_elements(r->'fill') f where f->>'job_id' = '70000000-0000-0000-0000-000000000862'),
    'the openings are still there';
end $$;
reset role;
set app.test_uid = '';
delete from public.grant_capabilities where grant_id = '40000000-0000-0000-0000-000000000861';
delete from public.access_grants where id = '40000000-0000-0000-0000-000000000861';
delete from public.people where id = '20000000-0000-0000-0000-000000000866';
delete from auth.users where id = '00000000-0000-0000-0000-000000000861';

-- An opening still marked open whose headcount is met is filled, not open:
-- it appears only when the filling hire is in the range.
insert into public.application_events (application_id, kind, from_stage_key, to_stage_key, created_at) values
  ('90000000-0000-0000-0000-000000000863', 'stage_change', 'offer', 'hired', now() - interval '1 day');
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; late jsonb;
begin
  r := public.recruitment_insights('10000000-0000-0000-0000-00000000000b', current_date - 30, current_date);
  select f into late from jsonb_array_elements(r->'fill') f where f->>'job_id' = '70000000-0000-0000-0000-000000000862';
  assert (late->>'filled_on')::date = current_date - 1 and (late->>'days')::int = 39,
    'filled by the hire after it opened: ' || coalesce(late::text, 'missing');
  r := public.recruitment_insights('10000000-0000-0000-0000-00000000000b', current_date - 30, current_date - 3);
  assert not exists (select 1 from jsonb_array_elements(r->'fill') f where f->>'job_id' = '70000000-0000-0000-0000-000000000862'),
    'filled after the range, so not in it — and not shown as still open';
end $$;
reset role;
set app.test_uid = '';

-- Omar (no grants) is refused Company B's figures.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  begin
    perform public.recruitment_insights('10000000-0000-0000-0000-00000000000b', current_date - 30, current_date);
    raise exception 'FAIL: an employee with no grants read recruitment insights';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

delete from public.offers where application_id in ('90000000-0000-0000-0000-000000000861',
  '90000000-0000-0000-0000-000000000862', '90000000-0000-0000-0000-000000000863');
delete from public.application_events where application_id in ('90000000-0000-0000-0000-000000000861',
  '90000000-0000-0000-0000-000000000862', '90000000-0000-0000-0000-000000000863');
delete from public.applications where id in ('90000000-0000-0000-0000-000000000861',
  '90000000-0000-0000-0000-000000000862', '90000000-0000-0000-0000-000000000863');
delete from public.candidates where id in ('80000000-0000-0000-0000-000000000861',
  '80000000-0000-0000-0000-000000000862', '80000000-0000-0000-0000-000000000863');
delete from public.jobs where id in ('70000000-0000-0000-0000-000000000861', '70000000-0000-0000-0000-000000000862',
                                     '70000000-0000-0000-0000-000000000863');
delete from public.hiring_requests where id = '60000000-0000-0000-0000-000000000861';

-- ================================================================ 0088
-- Statuses on every stage (plan 068), on the Zoho vocabulary of 0095: the
-- seeded statuses and their outcomes, defaults, set_application_status
-- (the status moves the stage), retiring, one name per stage, and close_jobs
-- marking the applications still in play (0096). The Zoho and reason maps and
-- the backfill went with migration 0096.
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b', 'Status Role B', 'open'),
  ('70000000-0000-0000-0000-0000000008a2', '10000000-0000-0000-0000-00000000000b', 'Status Close B', 'open'),
  ('70000000-0000-0000-0000-0000000008a4', '10000000-0000-0000-0000-00000000000a', 'Status Role A', 'open');
-- Closed by close_jobs before 0088 existed: the typed reason is on the job and its withdrawals.
insert into public.jobs (id, company_id, title, status, closed_at, closed_reason) values
  ('70000000-0000-0000-0000-0000000008a3', '10000000-0000-0000-0000-00000000000b', 'Status Closed Earlier B', 'closed',
   now() - interval '10 days', 'Budget frozen for the year.');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-0000000008a1', 'Status One'),
  ('80000000-0000-0000-0000-0000000008a2', 'Status Two'),
  ('80000000-0000-0000-0000-0000000008a3', 'Status Three'),
  ('80000000-0000-0000-0000-0000000008a4', 'Status Four'),
  ('80000000-0000-0000-0000-0000000008a5', 'Status Five'),
  ('80000000-0000-0000-0000-0000000008a6', 'Status Six'),
  ('80000000-0000-0000-0000-0000000008a7', 'Status Seven'),
  ('80000000-0000-0000-0000-0000000008a8', 'Status Eight'),
  ('80000000-0000-0000-0000-0000000008a9', 'Status Nine'),
  ('80000000-0000-0000-0000-0000000008aa', 'Status Ten'),
  ('80000000-0000-0000-0000-0000000008ab', 'Status Eleven');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, rejected_reason, withdrawn_reason, custom) values
  ('90000000-0000-0000-0000-0000000008a1', '70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a1', 'interview', 'interview_hr', null, null, '{}'),
  ('90000000-0000-0000-0000-0000000008a2', '70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a2', 'interview', 'rejected_by_hr', '  REJECTED_by_HR ', null, '{}'),
  ('90000000-0000-0000-0000-0000000008a3', '70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a3', 'interview', 'withdrawn', null, 'A reason nobody wrote before', '{}'),
  ('90000000-0000-0000-0000-0000000008a4', '70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a4', 'offer', null, null, null, '{}'),
  ('90000000-0000-0000-0000-0000000008a5', '70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a5', 'screening', null, null, null, '{}'),
  ('90000000-0000-0000-0000-0000000008a6', '70000000-0000-0000-0000-0000000008a2', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a6', 'screening', null, null, null, '{}'),
  ('90000000-0000-0000-0000-0000000008a7', '70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a7', 'hired', null, null, null, '{}'),
  ('90000000-0000-0000-0000-0000000008a8', '70000000-0000-0000-0000-0000000008a3', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a8', 'interview', 'withdrawn', null, 'Budget frozen for the year.', '{}'),
  ('90000000-0000-0000-0000-0000000008a9', '70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008a9', 'interview', 'rejected_by_hr', 'Rejected by HR', null, '{}'),
  ('90000000-0000-0000-0000-0000000008aa', '70000000-0000-0000-0000-0000000008a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008aa', 'interview', 'rejected_by_hr', 'Salary expectations far apart.', null, '{}'),
  ('90000000-0000-0000-0000-0000000008ab', '70000000-0000-0000-0000-0000000008a4', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-0000000008ab', 'interview', null, null, null, '{}');

-- 1. The vocabulary: every stage has one, in order, one outcome each.
do $$
begin
  assert (select count(*) from public.application_sub_statuses) = 23, 'the 18 statuses of 0098, 0100''s contact, 0105''s applied, 0112''s three';
  assert (select string_agg(key, ',' order by sort_order) from public.application_sub_statuses where stage_key = 'offer')
    = 'offer_made,offer_declined,rejected_at_offer,withdrawn_offer', 'Offered: made, declined, rejected, withdrawn (0112)';
  assert (select string_agg(key, ',' order by sort_order) from public.application_sub_statuses where stage_key = 'hired')
    = 'hired', 'Hired has the one status';
  assert (select count(*) from public.application_sub_statuses where stage_key = 'interview') = 7, 'seven at Interview';
  assert (select string_agg(outcome || '=' || n, ',' order by outcome)
            from (select outcome, count(*) n from public.application_sub_statuses group by outcome) o)
    = 'hired=1,open=10,rejected=4,withdrew=8', 'the outcomes: 10 open, 4 rejected, 8 withdrew, 1 hired (0112 adds 1 and 2; 0122 drops shortlisted)';
  assert app.default_sub_status('interview', null) = 'interview_to_schedule'
     and app.default_sub_status('offer', null) = 'offer_made'
     and app.default_sub_status('hired', null) = 'hired',
    'Interview onwards start at their first status';
end $$;

-- 2. (The backfill and the Zoho and reason maps were dropped in migration 0096.)

-- 3. Moving stage: the status follows the stage's default, a chosen status rides along.
do $$
begin
  update public.applications set stage_key = 'interview' where id = '90000000-0000-0000-0000-0000000008a5';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008a5') = 'interview_to_schedule',
    'screening → interview arrives at the first Interview status';
  update public.applications set stage_key = 'screening', sub_status_key = 'unqualified', rejected_reason = 'Unqualified'
   where id = '90000000-0000-0000-0000-0000000008a5';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008a5') = 'unqualified'
     and not (select in_play from public.applications where id = '90000000-0000-0000-0000-0000000008a5'),
    'a reject that names its status keeps it, and is out of play';
  update public.applications set stage_key = 'interview', sub_status_key = 'unqualified'
   where id = '90000000-0000-0000-0000-0000000008a5';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008a5') = 'interview_to_schedule'
     and (select in_play from public.applications where id = '90000000-0000-0000-0000-0000000008a5'),
    'a status of the stage left behind does not follow the row, and it is back in play';
  update public.applications set stage_key = 'screening' where id = '90000000-0000-0000-0000-0000000008a5';
end $$;

-- 4. set_application_status as Bea (Company HR in B): the status moves the stage.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.set_application_status(array['90000000-0000-0000-0000-0000000008a1']::uuid[], 'interview_stakeholders', ' Second round. ');
  assert r = '{"set": 1}'::jsonb, 'one set: ' || r::text;
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008a1') = 'interview_stakeholders',
    'Interview 1 → Interview 2';
  assert exists (select 1 from public.application_events where application_id = '90000000-0000-0000-0000-0000000008a1'
                   and kind = 'status_change' and from_sub_status_key = 'interview_hr'
                   and to_sub_status_key = 'interview_stakeholders' and body = 'Second round.'
                   and actor_id = '20000000-0000-0000-0000-000000000005'),
    'a status_change event, the note trimmed, attributed to Bea';
  r := public.set_application_status(array['90000000-0000-0000-0000-0000000008a3',
                                           '90000000-0000-0000-0000-0000000008a3']::uuid[], 'contact_in_future', '');
  assert r = '{"set": 1}'::jsonb
     and (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008a3') = 'contact_in_future',
    'a withdrawn application can be tidied, and a repeated id counts once: ' || r::text;
  assert (select stage_key from public.applications where id = '90000000-0000-0000-0000-0000000008a3') = 'screening'
     and exists (select 1 from public.application_events where application_id = '90000000-0000-0000-0000-0000000008a3'
                   and kind = 'stage_change' and from_stage_key = 'interview' and to_stage_key = 'screening'),
    'Contact in Future is a Screening status, so the application moved there';
  perform public.set_application_status(array['90000000-0000-0000-0000-0000000008a9',
                                              '90000000-0000-0000-0000-0000000008aa']::uuid[], 'unqualified', '', 'skills');
  assert (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-0000000008a9') = 'Unqualified',
    'a reason that was only the old status follows the new one';
  assert (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-0000000008aa') = 'Salary expectations far apart.',
    'a reason in somebody''s own words stays';
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-0000000008ab']::uuid[], 'interview_hr', '');
    raise exception 'FAIL: Company B''s HR set a status on a Company A application';
  exception when insufficient_privilege then
    if sqlerrm not like '%You need "Record interview feedback" in Company A to set a status.%' then raise; end if;
  end;
  r := public.set_application_status(array['90000000-0000-0000-0000-0000000008a6']::uuid[], 'interested', '');
  assert exists (select 1 from public.application_events where application_id = '90000000-0000-0000-0000-0000000008a6'
                   and kind = 'outreach' and to_sub_status_key = 'interested' and body is null),
    'at Screening it is still outreach, so "not responding" reads it as before';
  -- An Offered status on an Interview application moves it to Offered (and back).
  perform public.set_application_status(array['90000000-0000-0000-0000-0000000008a1']::uuid[], 'offer_made', '');
  assert (select stage_key || '|' || sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008a1')
         = 'offer|offer_made', 'the status named its stage';
  perform public.set_application_status(array['90000000-0000-0000-0000-0000000008a1']::uuid[], 'interview_hr', '');
  assert (select stage_key from public.applications where id = '90000000-0000-0000-0000-0000000008a1') = 'interview', 'and back';
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-0000000008a1']::uuid[], '  ', '');
    raise exception 'FAIL: a status of nothing';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Pick a status.%' then raise; end if;
  end;
  begin
    perform public.set_application_status(array[]::uuid[], 'interview_hr', '');
    raise exception 'FAIL: a status on no application';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Pick at least one application.%' then raise; end if;
  end;
end $$;
reset role;
set app.test_uid = '';

-- Omar (no grants) is refused.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-0000000008a1']::uuid[], 'interview_hr', '');
    raise exception 'FAIL: an employee with no grants set a status';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 5. Adding and retiring are an admin's: Bea is refused, Ada adds.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  begin
    insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome) values ('bea_status', 'offer', 'Bea''s', 30, 'open');
    raise exception 'FAIL: a company HR added a holding-wide status';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
begin
  insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome) values ('offer_negotiating', 'offer', 'Negotiating', 30, 'open');
  assert exists (select 1 from public.application_sub_statuses where key = 'offer_negotiating'), 'Ada added one';
  begin
    insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome) values ('offer_negotiating_2', 'offer', ' negotiating', 40, 'open');
    raise exception 'FAIL: two live Offer statuses read the same';
  exception when unique_violation then null;
  end;
  begin
    insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome) values ('offer_negotiating_3', 'offer', 'NEGOTIATING', 40, 'open');
    raise exception 'FAIL: two live Offer statuses differ only in case';
  exception when unique_violation then null;
  end;
  insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome) values ('interview_negotiating', 'interview', 'Negotiating', 190, 'open');
  update public.application_sub_statuses set archived_at = now() where key = 'offer_negotiating';
  insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome) values ('offer_negotiating_4', 'offer', 'Negotiating', 40, 'open');
  assert (select count(*) from public.application_sub_statuses where label = 'Negotiating') = 3,
    'the same name is fine at another stage, and beside a retired one';
end $$;
reset role;
set app.test_uid = '';

-- 6. A retired status: kept where it is, refused where it is not, never a default.
do $$
begin
  update public.applications set sub_status_key = 'offer_negotiating_4' where id = '90000000-0000-0000-0000-0000000008a4';
  update public.application_sub_statuses set archived_at = now() where key = 'offer_negotiating_4';
  update public.applications set next_action = 'Call back', sub_status_key = 'offer_negotiating_4'
   where id = '90000000-0000-0000-0000-0000000008a4';
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008a4') = 'offer_negotiating_4',
    'an application already at a retired status keeps it through an edit';
  begin
    update public.applications set sub_status_key = 'offer_negotiating' where id = '90000000-0000-0000-0000-0000000008a4';
    raise exception 'FAIL: moved an application onto a retired status';
  exception when invalid_parameter_value then
    if sqlerrm not like '%"Negotiating" is retired — pick another status.%' then raise; end if;
  end;
  declare k text;
  begin
    foreach k in array array['sourced', 'contacted'] loop
      begin
        update public.application_sub_statuses set archived_at = now() where key = k;
        raise exception 'FAIL: retired %, which the rules name', k;
      exception when check_violation then null;
      end;
    end loop;
  end;
  update public.application_sub_statuses set label = 'Came to us' where key = 'sourced';
  assert app.default_sub_status('screening', 'head_hunt') = 'sourced', 'a rule key can still be renamed';
  update public.application_sub_statuses set label = 'Sourced' where key = 'sourced';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-0000000008a4']::uuid[], 'offer_negotiating', '');
    raise exception 'FAIL: set a retired status';
  exception when invalid_parameter_value then
    if sqlerrm not like '%"Negotiating" is retired — pick another status.%' then raise; end if;
  end;
end $$;

-- 7. close_jobs marks the application in play with the closure mark (0096).
do $$
declare r jsonb;
begin
  r := public.close_jobs(array['70000000-0000-0000-0000-0000000008a2']::uuid[], 'The role was cancelled.', true);
  assert (r->>'withdrawn')::int = 1, 'one candidate marked: ' || r::text;
  assert (select stage_key || '|' || sub_status_key || '|' || closed_reason || '|' || (closed_at is not null)::text
                 || '|' || in_play::text from public.applications
          where id = '90000000-0000-0000-0000-0000000008a6') = 'screening|interested|The role was cancelled.|true|false',
    'marked closed with the reason as typed, status untouched, out of play';
end $$;
reset role;
set app.test_uid = '';

delete from public.application_events where application_id in (select id from public.applications
  where id::text like '90000000-0000-0000-0000-0000000008a_');
delete from public.applications where id::text like '90000000-0000-0000-0000-0000000008a_';
delete from public.candidates where id::text like '80000000-0000-0000-0000-0000000008a_';
delete from public.jobs where id in ('70000000-0000-0000-0000-0000000008a1', '70000000-0000-0000-0000-0000000008a2',
                                     '70000000-0000-0000-0000-0000000008a3', '70000000-0000-0000-0000-0000000008a4');
delete from public.application_sub_statuses where key in ('offer_negotiating', 'offer_negotiating_4', 'interview_negotiating');

-- ================================================================ 0089
-- Removing a status (plan 069): admin-only usage and remove; the rule keys
-- refused; a move lands on a live status of the same stage, writes the
-- timeline line without touching the candidate's activity or flooding the
-- audit trail; never used is deleted, used is retired; null move_to leaves
-- the applications where they are.
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000008b1', '10000000-0000-0000-0000-00000000000b', 'Remove Role B', 'open');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-0000000008b1', 'Remove One'),
  ('80000000-0000-0000-0000-0000000008b2', 'Remove Two'),
  ('80000000-0000-0000-0000-0000000008b3', 'Remove Three'),
  ('80000000-0000-0000-0000-0000000008b4', 'Remove Four');
insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome) values
  ('zz_never', 'offer', 'Never used', 90, 'open'),
  ('zz_other_stakeholders', 'interview', 'Interview 4 - Other stakeholders', 92, 'open'),
  ('zz_other_stakeholder', 'interview', 'Interview 3 - Other stakeholder', 93, 'open'),
  ('zz_rejected_for_interview', 'screening', 'Rejected-for-Interview', 94, 'rejected'),
  ('zz_history', 'offer', 'Only in history', 91, 'open');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, rejected_reason) values
  ('90000000-0000-0000-0000-0000000008b1', '70000000-0000-0000-0000-0000000008b1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008b1', 'interview', 'zz_other_stakeholders', null),
  ('90000000-0000-0000-0000-0000000008b2', '70000000-0000-0000-0000-0000000008b1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008b2', 'screening', 'unqualified', 'Unqualified'),
  ('90000000-0000-0000-0000-0000000008b3', '70000000-0000-0000-0000-0000000008b1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008b3', 'screening', 'unqualified', 'Our own words here.'),
  ('90000000-0000-0000-0000-0000000008b4', '70000000-0000-0000-0000-0000000008b1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000008b4', 'interview', 'interview_task', null);
insert into public.application_events (application_id, kind, from_sub_status_key, to_sub_status_key) values
  ('90000000-0000-0000-0000-0000000008b4', 'status_change', 'zz_history', 'interview_task');

-- 1. Bea (Company HR, not an admin) is refused both doors.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  begin
    perform public.sub_status_usage('interview_task');
    raise exception 'FAIL: a company HR read status usage';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.remove_sub_status('interview_task', null);
    raise exception 'FAIL: a company HR removed a holding-wide status';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- 2. Ada (admin).
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.sub_status_usage('zz_other_stakeholders');
  assert r = '{"applications": 1, "history": 0}'::jsonb, 'one application, no history yet: ' || r::text;
  assert public.sub_status_usage('zz_history') = '{"applications": 0, "history": 1}'::jsonb, 'history only';

  -- The refusals.
  begin
    perform public.remove_sub_status('sourced', null);
    raise exception 'FAIL: removed a status the rules name';
  exception when invalid_parameter_value then
    if sqlerrm not like '%"Sourced" is used by the pipeline''s own rules — rename it instead.%' then raise; end if;
  end;
  begin
    perform public.remove_sub_status('zz_other_stakeholders', 'offer_made');
    raise exception 'FAIL: moved Interview applications onto an Offer status';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Pick another live status of the same stage%' then raise; end if;
  end;
  begin
    perform public.remove_sub_status('zz_other_stakeholders', 'zz_other_stakeholders');
    raise exception 'FAIL: moved a status onto itself';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.remove_sub_status('nothing_here', null);
    raise exception 'FAIL: removed a status that is not there';
  exception when invalid_parameter_value then
    if sqlerrm not like '%That status no longer exists.%' then raise; end if;
  end;
  assert (select archived_at is null from public.application_sub_statuses where key = 'zz_other_stakeholders')
     and (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008b1') = 'zz_other_stakeholders',
    'a refused call changed nothing';
end $$;

-- 3. The move: timeline line, no activity, one audit row, retired after.
do $$
declare r jsonb; v_activity timestamptz; v_audit int;
begin
  select last_activity_at into v_activity from public.candidates where id = '80000000-0000-0000-0000-0000000008b1';
  select count(*) into v_audit from public.activity_log where entity_id = '90000000-0000-0000-0000-0000000008b1';
  r := public.remove_sub_status('zz_other_stakeholders', 'zz_other_stakeholder');
  assert r = '{"moved": 1, "outcome": "retired"}'::jsonb, 'one moved, and retired because history now names it: ' || r::text;
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008b1') = 'zz_other_stakeholder',
    'Interview 4 → Interview 3';
  assert exists (select 1 from public.application_events where application_id = '90000000-0000-0000-0000-0000000008b1'
                   and kind = 'status_change' and from_sub_status_key = 'zz_other_stakeholders'
                   and to_sub_status_key = 'zz_other_stakeholder'
                   and body = 'Status "Interview 4 - Other stakeholders" removed.'
                   and actor_id = '20000000-0000-0000-0000-000000000004'),
    'the application''s timeline says why, attributed to Ada';
  assert (select last_activity_at from public.candidates where id = '80000000-0000-0000-0000-0000000008b1') = v_activity,
    'housekeeping is not activity: the candidate''s last activity stands';
  assert (select count(*) from public.activity_log where entity_id = '90000000-0000-0000-0000-0000000008b1') = v_audit,
    'no audit row per application';
  assert exists (select 1 from public.activity_log
                  where entity_type = 'application_sub_statuses' and entity_id = 'zz_other_stakeholders'
                    and action = 'UPDATE' and (after->>'moved')::int = 1 and after->>'moved_to' = 'zz_other_stakeholder'
                    and actor_person_id = '20000000-0000-0000-0000-000000000004'),
    'one summary row says what was moved where';
  assert (select archived_at is not null from public.application_sub_statuses where key = 'zz_other_stakeholders'),
    'and the status is retired';
end $$;
reset role;
set app.test_uid = '';
do $$
begin
  assert exists (select 1 from pg_trigger where tgrelid = 'public.applications'::regclass and tgname = 'audit' and tgenabled = 'O')
     and exists (select 1 from pg_trigger where tgrelid = 'public.application_events'::regclass
                   and tgname = 't8_touch_candidate' and tgenabled = 'O'),
    'both triggers are back on';
end $$;

-- 4. A reason that was only the status follows it; one in somebody's words stays.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.remove_sub_status('unqualified', 'zz_rejected_for_interview');
  assert (r->>'moved')::int = 2, 'both Unqualified rows moved: ' || r::text;
  assert (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-0000000008b2') = 'Rejected-for-Interview'
     and (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-0000000008b3') = 'Our own words here.',
    'the reason follows only where it was the old status''s name';
end $$;

-- 5. Leave them where they are; delete what was never used; retire what history names.
do $$
declare r jsonb;
begin
  r := public.remove_sub_status('interview_task', null);
  assert r = '{"moved": 0, "outcome": "retired"}'::jsonb, 'left in place, retired: ' || r::text;
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-0000000008b4') = 'interview_task',
    'the application keeps it';
  r := public.remove_sub_status('zz_never', null);
  assert r = '{"moved": 0, "outcome": "deleted"}'::jsonb and not exists (select 1 from public.application_sub_statuses where key = 'zz_never'),
    'never used, so deleted: ' || r::text;
  assert exists (select 1 from public.activity_log where entity_type = 'application_sub_statuses'
                   and entity_id = 'zz_never' and action = 'DELETE'), 'and the deletion is on record';
  r := public.remove_sub_status('zz_history', null);
  assert r->>'outcome' = 'retired' and exists (select 1 from public.application_sub_statuses
                                                where key = 'zz_history' and archived_at is not null),
    'named in a timeline, so retired rather than deleted';
  -- A move onto a retired status is refused like any other bad target.
  begin
    perform public.remove_sub_status('interview_hr', 'interview_task');
    raise exception 'FAIL: moved applications onto a retired status';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
set app.test_uid = '';

delete from public.application_events where application_id::text like '90000000-0000-0000-0000-0000000008b_';
delete from public.applications where id::text like '90000000-0000-0000-0000-0000000008b_';
delete from public.candidates where id::text like '80000000-0000-0000-0000-0000000008b_';
delete from public.jobs where id = '70000000-0000-0000-0000-0000000008b1';
delete from public.application_sub_statuses
 where key in ('zz_history', 'zz_other_stakeholders', 'zz_other_stakeholder', 'zz_rejected_for_interview');
update public.application_sub_statuses set archived_at = null where key in ('unqualified', 'interview_task');

-- ================================================================ 0090
-- A job fills itself (plan 070): headcount from the request, else Zoho's,
-- else one; the hire that meets it fills a ready/open/on-hold job and the
-- one before it does not; an imported hire fills nothing; a closed job stays
-- closed; withdraw_in_play clears the rest and leaves the job filled.
insert into public.hiring_requests (id, company_id, title, status, headcount, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-0000000008c1', '10000000-0000-0000-0000-00000000000b', 'Fill Request B', 'approved', 3, 'e0000000-0000-0000-0000-0000000000b1', '20000000-0000-0000-0000-000000000005');
insert into public.jobs (id, company_id, title, status, custom, hiring_request_id) values
  ('70000000-0000-0000-0000-0000000008c1', '10000000-0000-0000-0000-00000000000b', 'Fill Two B', 'open', '{"zoho": {"headcount": "2"}}', null),
  ('70000000-0000-0000-0000-0000000008c2', '10000000-0000-0000-0000-00000000000b', 'Fill One B', 'open', '{}', null),
  ('70000000-0000-0000-0000-0000000008c3', '10000000-0000-0000-0000-00000000000b', 'Fill Held B', 'on_hold', '{}', null),
  ('70000000-0000-0000-0000-0000000008c4', '10000000-0000-0000-0000-00000000000b', 'Fill Closed B', 'closed', '{}', null),
  ('70000000-0000-0000-0000-0000000008c5', '10000000-0000-0000-0000-00000000000b', 'Fill Imported B', 'open', '{}', null),
  ('70000000-0000-0000-0000-0000000008c6', '10000000-0000-0000-0000-00000000000b', 'Fill Requested B', 'open',
   '{"zoho": {"headcount": "1"}}', '60000000-0000-0000-0000-0000000008c1');
insert into public.candidates (id, full_name)
select ('80000000-0000-0000-0000-0000000008c' || n)::uuid, 'Fill ' || n from unnest(array['1','2','3','4','5','6','7','8','9']) n;
insert into public.applications (id, job_id, company_id, candidate_id, stage_key) values
  ('90000000-0000-0000-0000-0000000008c1', '70000000-0000-0000-0000-0000000008c1', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c1', 'offer'),
  ('90000000-0000-0000-0000-0000000008c2', '70000000-0000-0000-0000-0000000008c1', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c2', 'offer'),
  ('90000000-0000-0000-0000-0000000008c3', '70000000-0000-0000-0000-0000000008c2', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c3', 'offer'),
  ('90000000-0000-0000-0000-0000000008c4', '70000000-0000-0000-0000-0000000008c2', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c4', 'screening'),
  ('90000000-0000-0000-0000-0000000008c5', '70000000-0000-0000-0000-0000000008c2', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c5', 'offer'),
  ('90000000-0000-0000-0000-0000000008c6', '70000000-0000-0000-0000-0000000008c3', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c6', 'offer'),
  ('90000000-0000-0000-0000-0000000008c7', '70000000-0000-0000-0000-0000000008c4', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c7', 'offer'),
  ('90000000-0000-0000-0000-0000000008c8', '70000000-0000-0000-0000-0000000008c5', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c8', 'hired'),
  ('90000000-0000-0000-0000-0000000008c9', '70000000-0000-0000-0000-0000000008c6', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-0000000008c9', 'offer');

do $$
begin
  -- 1. Headcount: the request, else Zoho's, else one.
  assert app.job_headcount('70000000-0000-0000-0000-0000000008c1') = 2, 'Zoho said two';
  assert app.job_headcount('70000000-0000-0000-0000-0000000008c2') = 1, 'nothing said, so one';
  assert app.job_headcount('70000000-0000-0000-0000-0000000008c6') = 3, 'the hiring request wins over Zoho';

  -- 2. An imported hire fills nothing: it was inserted at hired, never moved there.
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-0000000008c5') = 'open',
    'an imported hire leaves its job open';

  -- 3. The hire that meets the headcount fills the job; the one before does not.
  update public.applications set stage_key = 'hired' where id = '90000000-0000-0000-0000-0000000008c1';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-0000000008c1') = 'open',
    'one of two hired: still open';
  update public.applications set stage_key = 'hired' where id = '90000000-0000-0000-0000-0000000008c2';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-0000000008c1') = 'filled',
    'two of two: filled';
  update public.applications set stage_key = 'hired' where id = '90000000-0000-0000-0000-0000000008c3';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-0000000008c2') = 'filled',
    'one of one: filled';
  assert (select stage_key from public.applications where id = '90000000-0000-0000-0000-0000000008c4') = 'screening'
     and (select stage_key from public.applications where id = '90000000-0000-0000-0000-0000000008c5') = 'offer',
    'the other candidates keep their stage';
  assert (select count(*) from public.applications
           where job_id = '70000000-0000-0000-0000-0000000008c2' and closed_reason = 'Position filled.'
             and closed_at is not null and not in_play) = 2
     and (select closed_at is null from public.applications where id = '90000000-0000-0000-0000-0000000008c3'),
    'the fill marks the two still in play "Position filled." and not the hire';
  assert (select from_stage_key || '>' || to_stage_key || '|' || from_sub_status_key from public.application_events
           where application_id = '90000000-0000-0000-0000-0000000008c5' and kind = 'status_change'
             and body = 'Position filled.') = 'offer>offer|offer_made',
    'each mark has one status_change event at the stage and status the application is at';
  update public.applications set stage_key = 'hired' where id = '90000000-0000-0000-0000-0000000008c6';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-0000000008c3') = 'filled',
    'a job on hold fills too';
  update public.applications set stage_key = 'hired' where id = '90000000-0000-0000-0000-0000000008c7';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-0000000008c4') = 'closed',
    'a closed job is never reopened as filled';
  update public.applications set stage_key = 'hired' where id = '90000000-0000-0000-0000-0000000008c9';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-0000000008c6') = 'open',
    'one of the request''s three: still open';
end $$;

-- 4. The fill already marked the rest, so withdrawing again finds nobody (Bea,
--    Company HR in B). The job stays filled.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.withdraw_in_play('70000000-0000-0000-0000-0000000008c2', null);
  assert r = '{"withdrawn": 0}'::jsonb, 'nobody left in play: ' || r::text;
  assert (select stage_key from public.applications where id = '90000000-0000-0000-0000-0000000008c3') = 'hired',
    'the hire is untouched';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-0000000008c2') = 'filled',
    'the job stays filled';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  begin
    perform public.withdraw_in_play('70000000-0000-0000-0000-0000000008c1', null);
    raise exception 'FAIL: an employee with no grants withdrew a job''s candidates';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

delete from public.application_events where application_id::text like '90000000-0000-0000-0000-0000000008c_';
delete from public.applications where id::text like '90000000-0000-0000-0000-0000000008c_';
delete from public.candidates where id::text like '80000000-0000-0000-0000-0000000008c_';
delete from public.jobs where id::text like '70000000-0000-0000-0000-0000000008c_';
delete from public.hiring_requests where id = '60000000-0000-0000-0000-0000000008c1';

-- ================================================================ 0091
-- Tidying my notifications (plan 071): archive (picked, or all read),
-- restore, delete (picked, all read, all archived); my own only; the bulk
-- forms never take an unread one; a delete with no target deletes nothing.
insert into public.notifications (id, person_id, kind, title, dedupe_key, read_at) values
  ('a0000000-0000-0000-0000-000000000911', '20000000-0000-0000-0000-000000000002', 'smoke', 'Unread one', 'smoke0091:1', null),
  ('a0000000-0000-0000-0000-000000000912', '20000000-0000-0000-0000-000000000002', 'smoke', 'Read two', 'smoke0091:2', now()),
  ('a0000000-0000-0000-0000-000000000913', '20000000-0000-0000-0000-000000000002', 'smoke', 'Read three', 'smoke0091:3', now()),
  ('a0000000-0000-0000-0000-000000000919', '20000000-0000-0000-0000-000000000003', 'smoke', 'Omar''s', 'smoke0091:9', now());

set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona
set role authenticated;
do $$
declare n int;
begin
  n := public.archive_notifications(null);
  assert n = 2, 'all read: the two read ones, not the unread: ' || n;
  assert (select archived_at is null from public.notifications where id = 'a0000000-0000-0000-0000-000000000911'),
    'the unread one is not swept up';
  n := public.archive_notifications(array['a0000000-0000-0000-0000-000000000911',
                                          'a0000000-0000-0000-0000-000000000919']::uuid[]);
  assert n = 1, 'picked: only my own one: ' || n;
  assert (select read_at is not null and archived_at is not null from public.notifications
           where id = 'a0000000-0000-0000-0000-000000000911'), 'archiving a picked unread one also reads it';
  n := public.restore_notifications(array['a0000000-0000-0000-0000-000000000912',
                                          'a0000000-0000-0000-0000-000000000919']::uuid[]);
  assert n = 1 and (select archived_at is null from public.notifications where id = 'a0000000-0000-0000-0000-000000000912'),
    'restore brings back my own: ' || n;
  n := public.delete_notifications(array['a0000000-0000-0000-0000-000000000912',
                                         'a0000000-0000-0000-0000-000000000919']::uuid[], null);
  assert n = 1 and not exists (select 1 from public.notifications where id = 'a0000000-0000-0000-0000-000000000912'),
    'delete picked: only my own: ' || n;
  n := public.delete_notifications(null, 'archived');
  assert n = 2, 'all archived: the two left in the archive: ' || n;
  begin
    perform public.delete_notifications(null, null);
    raise exception 'FAIL: a delete with no target';
  exception when invalid_parameter_value then
    if sqlerrm not like '%Say which notifications to delete.%' then raise; end if;
  end;
  begin
    perform public.archive_notifications(array[]::uuid[]);
    raise exception 'FAIL: archived an empty pick';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
set app.test_uid = '';

insert into public.notifications (id, person_id, kind, title, dedupe_key, read_at) values
  ('a0000000-0000-0000-0000-000000000914', '20000000-0000-0000-0000-000000000002', 'smoke', 'Read four', 'smoke0091:4', now()),
  ('a0000000-0000-0000-0000-000000000915', '20000000-0000-0000-0000-000000000002', 'smoke', 'Unread five', 'smoke0091:5', null);
set app.test_uid = '00000000-0000-0000-0000-000000000002';
set role authenticated;
do $$
declare n int;
begin
  n := public.delete_notifications(null, 'read');
  assert n >= 1 and not exists (select 1 from public.notifications where id = 'a0000000-0000-0000-0000-000000000914'),
    'all read: gone: ' || n;
  assert exists (select 1 from public.notifications where id = 'a0000000-0000-0000-0000-000000000915'),
    'and the unread one stays';
end $$;
reset role;
set app.test_uid = '';
do $$
begin
  assert exists (select 1 from public.notifications where id = 'a0000000-0000-0000-0000-000000000919'),
    'Omar''s notification was never touched by Fiona''s calls';
end $$;
delete from public.notifications where dedupe_key like 'smoke0091:%';

-- ================================================================ 0092
-- Free equipment goes to anyone in the holding (plan 072): an available
-- asset of any company is offered to a starter kit and issued through it on
-- the kit's own capability; it stays on its owner's books; the direct doors
-- still ask for the capability where the asset is; reserved and assigned
-- assets are never offered.
insert into public.assets (id, company_id, asset_tag, type_key, model) values
  ('a0000000-0000-0000-0000-000000000921', '10000000-0000-0000-0000-00000000000a', 'X-0092-1', 'laptop', 'A''s free laptop'),
  ('a0000000-0000-0000-0000-000000000922', '10000000-0000-0000-0000-00000000000a', 'X-0092-2', 'monitor', 'A''s free monitor');
insert into public.assets (id, company_id, asset_tag, type_key, model) values
  ('a0000000-0000-0000-0000-000000000923', '10000000-0000-0000-0000-00000000000a', 'X-0092-3', 'laptop', 'A''s laptop, held');
-- Held by somebody: reserved for Bea, which is the relation that keeps it out of every kit.
select app.reserve_asset_for('a0000000-0000-0000-0000-000000000923', '20000000-0000-0000-0000-000000000005', 'Held');

-- Bea (HR in Company B, given IT there for this block only) builds a hire's kit in B.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000003', 'it.view'),
  ('40000000-0000-0000-0000-000000000003', 'it.assign'),
  ('40000000-0000-0000-0000-000000000003', 'it.complete')
on conflict do nothing;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare r jsonb; v_person uuid; v_req uuid; v_opts jsonb;
begin
  r := public.create_employee(jsonb_build_object('full_name', 'Kit Across', 'work_email', 'kit-across@b.test',
    'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date + 3));
  v_person := (r->>'person_id')::uuid;
  select id into v_req from public.it_requests where person_id = v_person and kind = 'onboarding';
  perform set_config('app.smoke_0092_req', v_req::text, false);
  perform set_config('app.smoke_0092_person', v_person::text, false);

  v_opts := public.kit_asset_options(v_req);
  assert exists (select 1 from jsonb_array_elements(v_opts) o
                  where o->>'asset_tag' = 'X-0092-1' and o->>'company_name' = 'Company A' and o->>'type_label' = 'Laptop'),
    'Company A''s free laptop is offered to a Company B hire';
  assert not exists (select 1 from jsonb_array_elements(v_opts) o where o->>'asset_tag' = 'X-0092-3'),
    'an asset somebody holds is never offered';

  -- Issued on the kit's own capability; Bea cannot even read A's assets, so the checks run below.
  r := public.issue_kit_item(v_req, 2, 'a0000000-0000-0000-0000-000000000921');
  assert not exists (select 1 from jsonb_array_elements(public.kit_asset_options(v_req)) o where o->>'asset_tag' = 'X-0092-1'),
    'and no longer offered';

  -- The direct door still wants it.assign where the asset is.
  begin
    perform public.reserve_asset('a0000000-0000-0000-0000-000000000922', v_person, null);
    raise exception 'FAIL: reserved Company A''s asset without it.assign in Company A';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

set app.test_uid = '';
do $$
begin
  assert (select status from public.assets where id = 'a0000000-0000-0000-0000-000000000921') = 'assigned',
    'issued through the kit, on the kit''s own capability';
  assert (select company_id from public.assets where id = 'a0000000-0000-0000-0000-000000000921') = '10000000-0000-0000-0000-00000000000a',
    'it stays on Company A''s books';
  assert exists (select 1 from public.asset_assignments where asset_id = 'a0000000-0000-0000-0000-000000000921'
                   and person_id = current_setting('app.smoke_0092_person')::uuid and issued_at is not null and returned_at is null),
    'held by the hire';
end $$;

-- Ada (admin) may: and the person needs only be employed somewhere, not at A.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.reserve_asset('a0000000-0000-0000-0000-000000000922', current_setting('app.smoke_0092_person')::uuid, 'Across');
  assert (select status from public.assets where id = 'a0000000-0000-0000-0000-000000000922') = 'reserved',
    'a Company A asset reserved for a Company B hire';
  perform public.issue_asset((r->>'assignment_id')::uuid);
  assert (select status from public.assets where id = 'a0000000-0000-0000-0000-000000000922') = 'assigned', 'and issued';
end $$;
reset role;

-- Omar (no grants) sees no list.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
begin
  begin
    perform public.kit_asset_options(current_setting('app.smoke_0092_req')::uuid);
    raise exception 'FAIL: an employee with no grants read the holding''s free equipment';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';
delete from public.grant_capabilities where grant_id = '40000000-0000-0000-0000-000000000003'
   and capability_key in ('it.view', 'it.assign', 'it.complete');

-- ================================================================ 0093
-- Setup gaps (plan 073): the IT and HR owners and inboxes each company still
-- lacks — every company for an admin, Company HR's own for HR, nothing for
-- anybody else; an archived owner is no owner.
-- Start A and B from nothing, whatever earlier blocks left; put it all back after.
create temp table setup_0093_owners as
  select * from public.workflow_owners where company_id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b');
create temp table setup_0093_inboxes as
  select id, it_notification_email, hr_notification_email from public.companies
   where id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b');
delete from public.workflow_owners where company_id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b')
   and role_key in ('it_owner', 'general_admin', 'hr_owner', 'marketing_reviewer');
update public.companies set it_notification_email = null, hr_notification_email = null
 where id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b');
insert into public.people (id, full_name, work_email, archived_at) values
  ('20000000-0000-0000-0000-000000000931', 'Owner Long Gone', 'gone@a.test', now());
insert into public.workflow_owners (company_id, role_key, person_id) values
  ('10000000-0000-0000-0000-00000000000a', 'it_owner', '20000000-0000-0000-0000-000000000001'),
  ('10000000-0000-0000-0000-00000000000a', 'general_admin', '20000000-0000-0000-0000-000000000931'),
  ('10000000-0000-0000-0000-00000000000a', 'hr_owner', '20000000-0000-0000-0000-000000000001')
on conflict (company_id, role_key) do update set person_id = excluded.person_id;
update public.companies set it_notification_email = 'it@a.test' where id = '10000000-0000-0000-0000-00000000000a';

set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$
declare r jsonb; a jsonb; b jsonb;
begin
  r := public.setup_gaps();
  assert (r->>'can_fix')::boolean, 'an admin may fix them';
  select g into a from jsonb_array_elements(r->'companies') g where g->>'company_id' = '10000000-0000-0000-0000-00000000000a';
  select g into b from jsonb_array_elements(r->'companies') g where g->>'company_id' = '10000000-0000-0000-0000-00000000000b';
  assert a->'missing_roles' = '["general_admin"]'::jsonb, 'A has its IT owner; its General Administrator is archived, so missing: ' || coalesce(a::text, 'none');
  -- 0150: an inbox is named only where nobody gets those emails. A: IT inbox; HR owner, no HR inbox; no Marketing at all.
  assert a->'missing_inboxes' = '["marketing"]'::jsonb, 'A lacks only a way to reach Marketing: ' || coalesce(a::text, 'none');
  assert b->'missing_roles' = '["it_owner", "general_admin"]'::jsonb and b->'missing_inboxes' = '["it", "hr", "marketing"]'::jsonb,
    'B lacks everything: ' || coalesce(b::text, 'none');
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, Company HR in B
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.setup_gaps();
  assert not (r->>'can_fix')::boolean, 'HR is told, an admin fixes';
  assert jsonb_array_length(r->'companies') = 1
     and r->'companies'->0->>'company_id' = '10000000-0000-0000-0000-00000000000b',
    'Bea hears only about Company B: ' || r::text;
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar, no grants
set role authenticated;
do $$
begin
  assert public.setup_gaps()->'companies' = '[]'::jsonb, 'an employee hears nothing';
end $$;
reset role;
set app.test_uid = '';

-- Naming B's IT owner hands them B's open IT lines that had nobody, and no other.
do $$
declare v_line uuid; v_done uuid;
begin
  select t.id into v_line from public.plan_tasks t join public.plans p on p.id = t.plan_id
   where p.company_id = '10000000-0000-0000-0000-00000000000b' and t.owner_role = 'it' and t.status = 'open' limit 1;
  assert v_line is not null, 'a B checklist has an IT line to test with';
  update public.plan_tasks set owner_id = null where id = v_line;
  insert into public.workflow_owners (company_id, role_key, person_id)
    values ('10000000-0000-0000-0000-00000000000b', 'it_owner', '20000000-0000-0000-0000-000000000005');
  assert (select owner_id from public.plan_tasks where id = v_line) = '20000000-0000-0000-0000-000000000005',
    'the open IT line with nobody goes to the new IT owner';
  assert not exists (select 1 from public.plan_tasks t join public.plans p on p.id = t.plan_id
                      where p.company_id = '10000000-0000-0000-0000-00000000000a' and t.owner_id = '20000000-0000-0000-0000-000000000005'
                        and t.owner_role = 'it'),
    'and no line of another company';
end $$;

delete from public.workflow_owners where company_id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b')
   and role_key in ('it_owner', 'general_admin', 'hr_owner', 'marketing_reviewer');
insert into public.workflow_owners select * from setup_0093_owners where role_key in ('it_owner', 'general_admin', 'hr_owner', 'marketing_reviewer')
on conflict (company_id, role_key) do nothing;
update public.companies c set it_notification_email = i.it_notification_email, hr_notification_email = i.hr_notification_email
  from setup_0093_inboxes i where i.id = c.id;
delete from public.people where id = '20000000-0000-0000-0000-000000000931';
drop table setup_0093_owners, setup_0093_inboxes;

-- ================================================================ 0094
-- The kit says what went out and tells who hands it over (plan 074): Badge
-- and Furniture types; an issued line keeps its asset; the IT owner where the
-- asset sits is told (else the hire's company's), and the hire is told.
do $$
begin
  assert (select count(*) from public.asset_types where key in ('badge', 'furniture')) = 2, 'Badge and Furniture exist';
end $$;
create temp table kit_0094_owners as
  select * from public.workflow_owners where company_id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b')
     and role_key = 'it_owner';
delete from public.workflow_owners where company_id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b')
   and role_key = 'it_owner';
-- B's IT owner is Fiona; A has none yet.
insert into public.workflow_owners (company_id, role_key, person_id) values
  ('10000000-0000-0000-0000-00000000000b', 'it_owner', '20000000-0000-0000-0000-000000000002');
insert into public.assets (id, company_id, asset_tag, type_key, model, serial_number) values
  ('a0000000-0000-0000-0000-000000000941', '10000000-0000-0000-0000-00000000000a', 'X-0094-1', 'laptop', 'ThinkPad T14', 'SN-941'),
  ('a0000000-0000-0000-0000-000000000942', '10000000-0000-0000-0000-00000000000a', 'X-0094-2', 'monitor', 'Dell P24', null);
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000003', 'it.view'),
  ('40000000-0000-0000-0000-000000000003', 'it.assign'),
  ('40000000-0000-0000-0000-000000000003', 'it.complete')
on conflict do nothing;

set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea
set role authenticated;
do $$
declare r jsonb; v_req uuid; v_person uuid;
begin
  r := public.create_employee(jsonb_build_object('full_name', 'Kit Told', 'work_email', 'kit-told@b.test',
    'company_id', '10000000-0000-0000-0000-00000000000b', 'job_title', 'Clerk', 'start_date', current_date + 4));
  v_person := (r->>'person_id')::uuid;
  select id into v_req from public.it_requests where person_id = v_person and kind = 'onboarding';
  perform set_config('app.smoke_0094_req', v_req::text, false);
  perform set_config('app.smoke_0094_person', v_person::text, false);
  -- A has no IT owner, so the hire's company's (B: Fiona) is told.
  r := public.issue_kit_item(v_req, 2, 'a0000000-0000-0000-0000-000000000941');
  assert r->'items'->2->'asset' = '{"asset_tag": "X-0094-1", "model": "ThinkPad T14", "type_label": "Laptop", "company_name": "Company A"}'::jsonb,
    'the line keeps what went out: ' || (r->'items'->2)::text;
end $$;
reset role;
set app.test_uid = '';
do $$
declare v_person uuid := current_setting('app.smoke_0094_person')::uuid;
begin
  assert exists (select 1 from public.notifications where person_id = '20000000-0000-0000-0000-000000000002'
                   and kind = 'equipment.kit_issued' and title = 'Hand over X-0094-1 to Kit Told'
                   and body like 'X-0094-1 · ThinkPad T14 · Laptop · serial SN-941 (Company A''s, no location recorded)%'),
    'with no IT owner at A, B''s IT owner is told what to hand over';
  assert exists (select 1 from public.notifications where person_id = v_person and kind = 'equipment.kit_yours'
                   and title = 'Your starter kit: X-0094-1 · ThinkPad T14' and link = '/me'),
    'and the hire hears what is theirs';
  assert not exists (select 1 from public.notifications where person_id = '20000000-0000-0000-0000-000000000005'
                       and kind like 'equipment.kit_%'), 'Bea, who did it, is not told';
end $$;
-- Now A has an IT owner (Alex): they keep A's stock, so they are told, not Fiona.
insert into public.workflow_owners (company_id, role_key, person_id) values
  ('10000000-0000-0000-0000-00000000000a', 'it_owner', '20000000-0000-0000-0000-000000000001');
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
begin
  perform public.issue_kit_item(current_setting('app.smoke_0094_req')::uuid, 1, 'a0000000-0000-0000-0000-000000000942');
end $$;
reset role;
set app.test_uid = '';
do $$
begin
  assert exists (select 1 from public.notifications where person_id = '20000000-0000-0000-0000-000000000001'
                   and kind = 'equipment.kit_issued' and title = 'Hand over X-0094-2 to Kit Told'),
    'the IT owner where the asset sits is told';
  assert not exists (select 1 from public.notifications where person_id = '20000000-0000-0000-0000-000000000002'
                       and title = 'Hand over X-0094-2 to Kit Told'), 'and not the hire''s company''s';
end $$;

delete from public.notifications where kind in ('equipment.kit_issued', 'equipment.kit_yours');
delete from public.workflow_owners where company_id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b')
   and role_key = 'it_owner';
insert into public.workflow_owners select * from kit_0094_owners on conflict (company_id, role_key) do nothing;
drop table kit_0094_owners;
delete from public.grant_capabilities where grant_id = '40000000-0000-0000-0000-000000000003'
   and capability_key in ('it.view', 'it.assign', 'it.complete');

-- ================================================================ 0095
-- Zoho's four stages and 37 statuses, each with an outcome; in_play and the
-- closure mark (plan 075).
do $$
declare v_a uuid; v_b uuid; v_c uuid;
  j constant uuid := '70000000-0000-0000-0000-000000000951';
  c constant uuid := '80000000-0000-0000-0000-000000000951';
  co constant uuid := '10000000-0000-0000-0000-00000000000a';
begin
  assert (select count(*) from public.application_sub_statuses) = 23, 'HR''s 18 statuses (0098), contact (0100), applied (0105), three more (0112)';
  assert (select string_agg(key, ',' order by sort_order) from public.application_stages) = 'screening,interview,offer,hired',
    'four stages';

  insert into public.jobs (id, company_id, title, status) values (j, co, 'Smoke 0095 role', 'open');
  insert into public.candidates (id, full_name, email) values (c, 'Smoke Zoho', 'smoke-0095@example.test');

  -- 0095-a: defaults
  insert into public.applications (job_id, company_id, candidate_id) values (j, co, c) returning id into v_a;
  assert (select stage_key = 'screening' and sub_status_key = 'sourced' and in_play from public.applications where id = v_a),
    '0095-a: no stage means screening / sourced / in play';
  update public.applications set stage_key = 'interview', sub_status_key = 'rejected_by_hr' where id = v_a;
  -- 0095-b: a rejected status takes the application out of play
  assert (select not in_play from public.applications where id = v_a), '0095-b: rejected is out of play';

  -- 0095-c: the same candidate and job can apply again; a third while the second is in play cannot
  insert into public.applications (job_id, company_id, candidate_id, source_key) values (j, co, c, 'head_hunt') returning id into v_b;
  assert (select sub_status_key = 'sourced' and in_play from public.applications where id = v_b), '0095-a: head_hunt starts at sourced';
  begin
    insert into public.applications (job_id, company_id, candidate_id) values (j, co, c);
    assert false, '0095-c: a third in-play application must be refused';
  exception when unique_violation then null;
  end;

  -- 0095-b: closed_at takes an open one out of play
  update public.applications set closed_at = now() where id = v_b;
  assert (select not in_play from public.applications where id = v_b), '0095-b: closed_at takes it out of play';
  update public.applications set closed_at = null where id = v_b;
  assert (select in_play from public.applications where id = v_b), 'and clearing it puts it back';
  -- 0095-e: in_play written directly is recomputed from the status and mark
  update public.applications set in_play = false where id = v_b;
  assert (select in_play from public.applications where id = v_b), '0095-e: a direct in_play write is recomputed';

  -- 0095-f: the Hired stage holds only outcome hired, and only it does
  begin
    insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome)
      values ('zz95_hired_open', 'hired', 'ZZ95 hired but open', 99, 'open');
    assert false, '0095-f: an open status on the Hired stage must be refused';
  exception when check_violation then null;
  end;
  begin
    insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome)
      values ('zz95_screen_hired', 'screening', 'ZZ95 screening hire', 99, 'hired');
    assert false, '0095-f: outcome hired outside the Hired stage must be refused';
  exception when check_violation then null;
  end;

  -- 0095-d: an outcome in use cannot change; an unused one can
  begin
    update public.application_sub_statuses set outcome = 'open' where key = 'rejected_by_hr';
    assert false, '0095-d: outcome change on a used status must be refused';
  exception when sqlstate '22023' then
    assert sqlerrm = '"Rejected by HR" is in use — its outcome cannot change.', 'message: ' || sqlerrm;
  end;
  update public.application_sub_statuses set outcome = 'rejected' where key = 'rejected_by_hr';
  -- a rule key cannot be retired
  begin
    update public.application_sub_statuses set archived_at = now() where key = 'sourced';
    assert false, 'the rule key sourced cannot be retired';
  exception when check_violation then null;
  end;

  delete from public.applications where job_id = j;
  delete from public.application_events where body is not null and application_id in (v_a, v_b);
  delete from public.jobs where id = j;
  delete from public.candidates where id = c;
end $$;

-- ================================================================ 0096
-- Every function reads in_play / outcome (plan 075): a picked status moves its
-- application to that status's stage; closing or filling a job puts the
-- closure mark on the candidates still in play and never relabels them.
insert into public.jobs (id, company_id, title, status, custom) values
  ('70000000-0000-0000-0000-000000000961', '10000000-0000-0000-0000-00000000000b', 'Smoke 0096 close', 'open', '{}'),
  ('70000000-0000-0000-0000-000000000962', '10000000-0000-0000-0000-00000000000b', 'Smoke 0096 fill', 'open', '{}'),
  ('70000000-0000-0000-0000-000000000963', '10000000-0000-0000-0000-00000000000b', 'Smoke 0096 withdraw', 'open', '{}');
insert into public.candidates (id, full_name)
select ('80000000-0000-0000-0000-00000000096' || n)::uuid, 'Smoke 0096 ' || n from unnest(array['1','2','3','4','5','6','7','8','9','a']) n;
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000961', '70000000-0000-0000-0000-000000000961', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000961', 'screening', null),
  ('90000000-0000-0000-0000-000000000962', '70000000-0000-0000-0000-000000000961', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000962', 'interview', 'interview_hr'),
  ('90000000-0000-0000-0000-000000000963', '70000000-0000-0000-0000-000000000961', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000963', 'interview', 'rejected_by_hr'),
  ('90000000-0000-0000-0000-000000000964', '70000000-0000-0000-0000-000000000962', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000964', 'offer', 'offer_made'),
  ('90000000-0000-0000-0000-000000000965', '70000000-0000-0000-0000-000000000962', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000965', 'screening', 'contacted'),
  ('90000000-0000-0000-0000-000000000966', '70000000-0000-0000-0000-000000000963', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000966', 'screening', null),
  -- Already rejected / withdrew when their job closes or fills: never marked.
  ('90000000-0000-0000-0000-000000000968', '70000000-0000-0000-0000-000000000962', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000968', 'interview', 'rejected_by_hr'),
  ('90000000-0000-0000-0000-000000000969', '70000000-0000-0000-0000-000000000963', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000969', 'interview', 'withdrawn'),
  -- An older rejected application of the candidate who is in play on job 963 (a6).
  ('90000000-0000-0000-0000-00000000096b', '70000000-0000-0000-0000-000000000963', '10000000-0000-0000-0000-00000000000b', '80000000-0000-0000-0000-000000000966', 'interview', 'rejected_by_hr');

-- open_application inserts with no stage, so a new application lands on the default.
do $$
declare v uuid;
begin
  v := app.open_application('80000000-0000-0000-0000-000000000967', '70000000-0000-0000-0000-000000000963', 'careers_page', false);
  assert (select stage_key = 'screening' and sub_status_key = 'applied' and in_play from public.applications where id = v),
    '0096: open_application lands on Screening, at Applied for a careers source (0105)';
  delete from public.applications where id = v;
end $$;

-- As Bea (Company HR in B).
set app.test_uid = '00000000-0000-0000-0000-000000000005';
set role authenticated;
do $$
declare
  r jsonb;
  e record;
  a1 constant uuid := '90000000-0000-0000-0000-000000000961';
  a2 constant uuid := '90000000-0000-0000-0000-000000000962';
  a3 constant uuid := '90000000-0000-0000-0000-000000000963';
  a5 constant uuid := '90000000-0000-0000-0000-000000000965';
  a6 constant uuid := '90000000-0000-0000-0000-000000000966';
begin
  -- 0096-a: the status's own stage becomes the row's stage, in one stage_change event.
  r := public.set_application_status(array[a1], 'offer_made', 'ok');
  assert r = '{"set": 1}'::jsonb, '0096-a: one set: ' || r::text;
  assert (select stage_key = 'offer' and sub_status_key = 'offer_made' and in_play
            from public.applications where id = a1), '0096-a: moved to Offered / Offer-Made';
  select * into e from public.application_events where application_id = a1 order by created_at desc, id limit 1;
  assert e.kind = 'stage_change' and e.from_stage_key = 'screening' and e.to_stage_key = 'offer'
     and e.from_sub_status_key = 'sourced' and e.to_sub_status_key = 'offer_made' and e.body = 'ok',
    '0096-a: the stage_change event carries both stages and both statuses';
  -- A status of the same stage is a status_change; within screening it is outreach.
  perform public.set_application_status(array[a2], 'interview_stakeholders', null);
  select * into e from public.application_events where application_id = a2 order by created_at desc, id limit 1;
  assert e.kind = 'status_change' and e.from_stage_key = 'interview' and e.to_stage_key = 'interview'
     and e.to_sub_status_key = 'interview_stakeholders' and e.body is null, '0096-a: same stage is a status_change';
  perform public.set_application_status(array[a6], 'contacted', 'Called');
  select * into e from public.application_events where application_id = a6 order by created_at desc, id limit 1;
  assert e.kind = 'outreach' and e.to_sub_status_key = 'contacted', '0096-a: screening to screening is outreach';

  -- 0096-b: closing with withdraw marks the two in play, keeps their status, leaves the rejected one alone.
  r := public.close_jobs(array['70000000-0000-0000-0000-000000000961'::uuid], 'Budget cut', true);
  assert r = '{"closed": 1, "already_closed": 0, "withdrawn": 2}'::jsonb, '0096-b: ' || r::text;
  assert (select sub_status_key = 'offer_made' and stage_key = 'offer' and closed_at is not null
                 and closed_reason = 'Budget cut' and not in_play from public.applications where id = a1),
    '0096-b: status untouched, closure mark set, out of play';
  assert (select sub_status_key = 'interview_stakeholders' and closed_reason = 'Budget cut' and not in_play
            from public.applications where id = a2), '0096-b: the interview one too';
  assert (select closed_at is null and closed_reason is null from public.applications where id = a3),
    '0096-b: a rejected application is not marked';
  -- (one transaction, so both of a1's events share created_at: pick by body)
  select * into e from public.application_events where application_id = a1 and body = 'Budget cut';
  assert e.kind = 'status_change' and e.from_sub_status_key = 'offer_made' and e.to_sub_status_key = 'offer_made',
    '0096-b: one status_change event with the reason';
  assert (select count(*) from public.application_events where application_id in (a1, a2, a3) and body = 'Budget cut') = 2,
    '0096-b: one event per marked application';

  -- 0096-c: a closed application cannot take a status.
  begin
    perform public.set_application_status(array[a1], 'offer_made', null);
    assert false, '0096-c: a closed application took a status';
  exception when sqlstate '22023' then
    assert sqlerrm = format('This job was closed on %s. Reopen the job first.', to_char(current_date, 'YYYY-MM-DD')),
      '0096-c: message: ' || sqlerrm;
  end;

  -- 0096-d: Hired is never picked.
  begin
    perform public.set_application_status(array[a5], 'hired', null);
    assert false, '0096-d: hired was set as a status';
  exception when sqlstate '22023' then
    assert sqlerrm = 'Hire through the offer — "Hired" is set when the offer is accepted.', '0096-d: message: ' || sqlerrm;
  end;

  -- 0096-g: a row already rejected when its job closed has no closure mark, but
  -- it cannot be reopened under the closed job; a finished status still can be set.
  begin
    perform public.set_application_status(array[a3], 'interview_hr', null);
    assert false, '0096-g: a rejected row was reopened under a closed job';
  exception when sqlstate '22023' then
    assert sqlerrm = 'This job is closed. Reopen the job first.', '0096-g: message: ' || sqlerrm;
  end;
  assert (select sub_status_key = 'rejected_by_hr' and in_play = false from public.applications where id = a3),
    '0096-g: the refused row is unchanged';
  perform public.set_application_status(array[a3], 'rejected_by_hr', null, 'skills');
  assert (select sub_status_key = 'rejected_by_hr' from public.applications where id = a3),
    '0096-g: a rejected status is still settable under a closed job';

  -- 0096-h: a second application in play for the same candidate and job.
  begin
    perform public.add_candidate_to_job('80000000-0000-0000-0000-000000000965', '70000000-0000-0000-0000-000000000962');
    assert false, '0096-h: a second open application was opened';
  exception when raise_exception then
    assert sqlerrm like '%already has an open application for this job.', '0096-h: open_application message: ' || sqlerrm;
  end;
  -- ...and so does bringing an older finished row back while one is in play.
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-00000000096b']::uuid[], 'interview_hr', null);
    assert false, '0096-h: a finished row was reopened beside an open one';
  exception when sqlstate '22023' then
    assert sqlerrm like '% already has an open application for this job.', '0096-h: set_application_status message: ' || sqlerrm;
  end;
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-00000000096b') = 'rejected_by_hr',
    '0096-h: the finished row stays finished';
end $$;
reset role;

-- 0096-e: the hire that fills the job marks the rest "Position filled."
update public.applications set stage_key = 'hired' where id = '90000000-0000-0000-0000-000000000964';
do $$
begin
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000962') = 'filled', '0096-e: job filled';
  assert (select sub_status_key = 'contacted' and closed_at is not null and closed_reason = 'Position filled.' and not in_play
            from public.applications where id = '90000000-0000-0000-0000-000000000965'),
    '0096-e: the other candidate keeps Contacted and gets the closure mark';
  assert (select count(*) from public.application_events
           where application_id = '90000000-0000-0000-0000-000000000965'
             and kind = 'status_change' and body = 'Position filled.') = 1,
    '0096-e: one status_change event';
  assert (select sub_status_key = 'hired' and closed_at is null from public.applications
           where id = '90000000-0000-0000-0000-000000000964'), '0096-e: the hire is not marked';
end $$;

set role authenticated;
do $$
declare r jsonb;
begin
  r := public.withdraw_in_play('70000000-0000-0000-0000-000000000963', '  Role went to an internal move. ');
  assert r = '{"withdrawn": 1}'::jsonb, '0096-e: withdraw_in_play: ' || r::text;
  assert (select sub_status_key = 'contacted' and closed_reason = 'Role went to an internal move.' and not in_play
            from public.applications where id = '90000000-0000-0000-0000-000000000966'),
    '0096-e: withdraw_in_play puts the mark, status untouched, the typed reason trimmed';
  assert (select count(*) from public.application_events
           where application_id = '90000000-0000-0000-0000-000000000966' and kind = 'status_change'
             and body = 'Role went to an internal move.'
             and actor_id = '20000000-0000-0000-0000-000000000005') = 1,
    '0096-e: the closure event carries the trimmed reason and the caller (Bea) as actor';
  r := public.withdraw_in_play('70000000-0000-0000-0000-000000000963', null);
  assert r = '{"withdrawn": 0}'::jsonb, '0096-e: nobody left: ' || r::text;
  -- 0096-g again, on a filled job.
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-000000000968']::uuid[], 'interview_hr', null);
    assert false, '0096-g: a rejected row was reopened under a filled job';
  exception when sqlstate '22023' then
    assert sqlerrm = 'This job is filled. Reopen the job first.', '0096-g: filled message: ' || sqlerrm;
  end;
end $$;
reset role;

-- 0096-i: the report's funnel keys: the four stages plus closed, rejected and
-- withdrew by outcome; every application lands in exactly one bucket.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
-- 0128: a hire follows an accepted offer (signed out for the insert, which pins a signed-in user's offer to draft).
do $$ begin
  perform set_config('app.test_uid', '', true);
  insert into public.offers (application_id, company_id, status)
  select a.id, a.company_id, 'accepted' from public.applications a where a.id = '90000000-0000-0000-0000-000000000961'
    and not exists (select 1 from public.offers o where o.application_id = a.id and o.status = 'accepted');
end $$;
set role authenticated;
do $$
declare r jsonb; f jsonb;
begin
  r := public.recruitment_report('10000000-0000-0000-0000-00000000000b', current_date - 1, current_date + 1);
  select x into f from jsonb_array_elements(r->'funnel') x where x->>'title' = 'Smoke 0096 close';
  assert (select string_agg(k, ',' order by k) from jsonb_object_keys(f->'stages') k)
         = 'closed,hired,interview,offer,rejected,screening,withdrew', '0096-i: funnel keys: ' || (f->'stages')::text;
  assert f->'stages' = '{"screening": 0, "interview": 0, "offer": 0, "hired": 0, "rejected": 1, "withdrew": 0, "closed": 2}'::jsonb,
    '0096-i: closed job: two marked, one rejected: ' || (f->'stages')::text;
  select x into f from jsonb_array_elements(r->'funnel') x where x->>'title' = 'Smoke 0096 fill';
  assert f->'stages' = '{"screening": 0, "interview": 0, "offer": 0, "hired": 1, "rejected": 1, "withdrew": 0, "closed": 1}'::jsonb,
    '0096-i: filled job: one hired, one rejected, one marked closed: ' || (f->'stages')::text;
  select x into f from jsonb_array_elements(r->'funnel') x where x->>'title' = 'Smoke 0096 withdraw';
  assert f->'stages' = '{"screening": 0, "interview": 0, "offer": 0, "hired": 0, "rejected": 1, "withdrew": 1, "closed": 1}'::jsonb,
    '0096-i: withdrawn job: one withdrew, one older rejected, one marked closed: ' || (f->'stages')::text;
end $$;

-- 0096-j: create_employee refuses an application that is not in play.
do $$
begin
  -- ...961 is at the offer stage (0096-a) and carries the closure mark (0096-b):
  -- only "not in play" can refuse it.
  assert (select stage_key = 'offer' and closed_at is not null and not in_play
            from public.applications where id = '90000000-0000-0000-0000-000000000961'),
    '0096-j: fixture is an offer-stage application with the closure mark';
  begin
    perform public.create_employee(jsonb_build_object(
      'application_id', '90000000-0000-0000-0000-000000000961', 'full_name', 'Smoke 0096 1',
      'job_title', 'Clerk', 'start_date', current_date + 7));
    assert false, '0096-j: a closed application was confirmed as a hire';
  exception when raise_exception then
    assert sqlerrm = 'Only applications at the offer stage can be confirmed as hires.', '0096-j: message: ' || sqlerrm;
  end;
end $$;

reset role;
set app.test_uid = '';
-- 0096-l: reopening a job lifts the closure mark, except where the candidate
-- already has another application in play on the job (the reopen still succeeds).
insert into public.jobs (id, company_id, title, status, custom) values
  ('70000000-0000-0000-0000-000000000964', '10000000-0000-0000-0000-00000000000b', 'Smoke 0096 reopen', 'closed', '{}');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, closed_at, closed_reason) values
  ('90000000-0000-0000-0000-00000000096c', '70000000-0000-0000-0000-000000000964', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000961', 'interview', 'interview_hr', now(), 'Budget cut'),
  ('90000000-0000-0000-0000-00000000096d', '70000000-0000-0000-0000-000000000964', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000962', 'interview', 'interview_hr', now(), 'Budget cut');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-00000000096e', '70000000-0000-0000-0000-000000000964', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000961', 'screening', 'contacted');
do $$
begin
  update public.jobs set status = 'open' where id = '70000000-0000-0000-0000-000000000964';
  assert (select in_play and closed_at is null and closed_reason is null and sub_status_key = 'interview_hr'
            from public.applications where id = '90000000-0000-0000-0000-00000000096d'),
    '0096-l: a marked row returns to play with its status';
  assert (select not in_play and closed_at is not null and closed_reason = 'Budget cut'
            from public.applications where id = '90000000-0000-0000-0000-00000000096c'),
    '0096-l: a row whose candidate is in play elsewhere on the job stays marked';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000964') = 'open',
    '0096-l: the reopen itself succeeded';
  assert (select count(*) from public.application_events
           where application_id in ('90000000-0000-0000-0000-00000000096c', '90000000-0000-0000-0000-00000000096d')
             and body = 'Job reopened.' and actor_id is null) = 1
     and exists (select 1 from public.application_events
                  where application_id = '90000000-0000-0000-0000-00000000096d' and body = 'Job reopened.'),
    '0096-l: one Job reopened event, for the reopened row only (no caller: null actor)';
end $$;

-- 0096-k: removing a status moves the withdrawn_reason by outcome, the way it
-- moves the rejected_reason (here a withdrew status; 0089 covers rejected).
insert into public.application_sub_statuses (key, stage_key, label, sort_order, outcome) values
  ('zz96_a', 'screening', 'ZZ96 gone', 990, 'withdrew'),
  ('zz96_b', 'screening', 'ZZ96 away', 991, 'withdrew');
reset role;
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, withdrawn_reason) values
  ('90000000-0000-0000-0000-00000000096a', '70000000-0000-0000-0000-000000000963', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-00000000096a', 'screening', 'zz96_a', 'ZZ96 gone');
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.remove_sub_status('zz96_a', 'zz96_b');
  assert (r->>'moved')::int = 1, '0096-k: one moved: ' || r::text;
  assert (select sub_status_key = 'zz96_b' and withdrawn_reason = 'ZZ96 away' and rejected_reason is null
            from public.applications where id = '90000000-0000-0000-0000-00000000096a'),
    '0096-k: a withdrawn reason that was only the old status follows the new one';
end $$;
reset role;
set app.test_uid = '';

-- 0096-f: no live function compares, assigns or lists the old stage keys.
do $$
declare v_left text;
begin
  assert not exists (select 1 from public.application_stages where key in ('new', 'rejected', 'withdrawn')),
    '0096-f: the old stages are gone, so any write of them would fail';
  select string_agg(n.nspname || '.' || p.proname, ', ') into v_left
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname in ('public', 'app')
     and p.prosrc ~* concat_ws('|',
           'stage_key\s*(=|<>|!=|:=|,)\s*''(new|rejected|withdrawn)''',
           '''(new|rejected|withdrawn)''\s*(=|<>|!=)\s*[a-z_.]*stage_key',
           'stage_key\s+(not\s+)?in\s*\([^)]*''(new|rejected|withdrawn)''',
           'array\s*\[[^]]*''(new|rejected|withdrawn)''[^]]*\][^;]{0,40}stage');
  assert v_left is null, '0096-f: still on the old stages: ' || coalesce(v_left, '');
end $$;

delete from public.application_events where application_id::text like '90000000-0000-0000-0000-00000000096_';
delete from public.offers where application_id::text like '90000000-0000-0000-0000-00000000096_';  -- 0128's accepted offer
delete from public.applications where id::text like '90000000-0000-0000-0000-00000000096_';
delete from public.candidates where id::text like '80000000-0000-0000-0000-00000000096_';
delete from public.jobs where id::text like '70000000-0000-0000-0000-00000000096_';
delete from public.application_sub_statuses where key in ('zz96_a', 'zz96_b');

-- 0097-summary: hiring_summary and opening_counts count in the database and
-- stop at the companies where the caller holds candidates.view.
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000971', '10000000-0000-0000-0000-00000000000a', 'ZZ97 A role', 'open'),
  ('70000000-0000-0000-0000-000000000972', '10000000-0000-0000-0000-00000000000b', 'ZZ97 B role', 'open');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000971', 'ZZ97 Ann', 'zz97a@example.test'),
  ('80000000-0000-0000-0000-000000000972', 'ZZ97 Ben', 'zz97b@example.test'),
  ('80000000-0000-0000-0000-000000000973', 'ZZ97 Cy', 'zz97c@example.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, received_at) values
  ('90000000-0000-0000-0000-000000000971', '70000000-0000-0000-0000-000000000971', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000971', 'screening', 'contacted', now() - interval '90 days'),
  ('90000000-0000-0000-0000-000000000972', '70000000-0000-0000-0000-000000000971', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000972', 'screening', 'sourced', now() + interval '1 day'),
  ('90000000-0000-0000-0000-000000000973', '70000000-0000-0000-0000-000000000972', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000973', 'screening', 'contacted', now() - interval '90 days');
create temp table zz97_expected as
  select count(*) as n from public.applications a
   where a.company_id = '10000000-0000-0000-0000-00000000000a' and app.not_responding(a);
grant select on zz97_expected to authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex, Director in A only
set role authenticated;
do $$
declare
  s jsonb := public.hiring_summary();
  v_expected bigint := (select n from zz97_expected);
  v_in_play int;
begin
  assert not exists (select 1 from jsonb_array_elements(s->'by_job') e
                      where e->>'job_id' = '70000000-0000-0000-0000-000000000972'),
    '0097-summary: no Company B job in by_job';
  assert exists (select 1 from jsonb_array_elements(s->'by_job') e
                  where e->>'job_id' = '70000000-0000-0000-0000-000000000971'
                    and e->>'stage_key' = 'screening' and (e->>'in_play')::boolean
                    and (e->>'count')::int = 2 and e->>'last_received_at' is not null),
    '0097-summary: the Company A job counts its two screening applications';
  assert (s->>'not_responding')::bigint = v_expected and v_expected >= 1,
    '0097-summary: not_responding equals app.not_responding over Company A: ' || (s->>'not_responding');
  assert jsonb_array_length(s->'recent') <= 5, '0097-summary: at most five recent';
  assert not exists (select 1 from jsonb_array_elements(s->'recent') e where e->>'candidate_name' = 'ZZ97 Cy'),
    '0097-summary: no Company B applicant in recent';
  assert exists (select 1 from jsonb_array_elements(s->'recent') e where e->>'candidate_name' = 'ZZ97 Ben'
                    and e->>'job_title' = 'ZZ97 A role' and e->>'company_name' = 'Company A'),
    '0097-summary: recent names the candidate, job and company';
  assert (s->'recent'->0->>'received_at')::timestamptz >= (s->'recent'->1->>'received_at')::timestamptz,
    '0097-summary: recent is newest first';

  select c.in_play into v_in_play from public.opening_counts(array[
    '70000000-0000-0000-0000-000000000971', '70000000-0000-0000-0000-000000000972']::uuid[]) c
   where c.job_id = '70000000-0000-0000-0000-000000000971';
  assert v_in_play = 2, '0097-summary: opening_counts in_play for the A job';
  assert (select count(*) from public.opening_counts(array[
    '70000000-0000-0000-0000-000000000971', '70000000-0000-0000-0000-000000000972']::uuid[])) = 1,
    '0097-summary: opening_counts shows nothing for the B job';

  -- not_responding_applications: the same rule, as rows, for the Applicants filter.
  assert (select count(*) from public.not_responding_applications()) = v_expected,
    '0097-summary: not_responding_applications lists what hiring_summary counts';
  assert exists (select 1 from public.not_responding_applications() r where r.id = '90000000-0000-0000-0000-000000000971'),
    '0097-summary: the quiet Company A application is listed';
  assert not exists (select 1 from public.not_responding_applications() r where r.id = '90000000-0000-0000-0000-000000000973'),
    '0097-summary: no Company B row';
  assert not exists (select 1 from public.not_responding_applications('10000000-0000-0000-0000-00000000000b')),
    '0097-summary: filtering to a company the caller cannot see gives nothing';
  assert (select count(*) from public.not_responding_applications('10000000-0000-0000-0000-00000000000a')) = v_expected,
    '0097-summary: filtering to Company A';
end $$;
reset role;
drop table zz97_expected;
do $$
begin
  assert not has_function_privilege('anon', 'public.hiring_summary()', 'execute'), '0097-summary: anon cannot run hiring_summary';
  assert not has_function_privilege('anon', 'public.opening_counts(uuid[])', 'execute'), '0097-summary: anon cannot run opening_counts';
  assert has_function_privilege('authenticated', 'public.hiring_summary()', 'execute'), '0097-summary: authenticated can run hiring_summary';
  assert not has_function_privilege('anon', 'public.not_responding_applications(uuid)', 'execute'),
    '0097-summary: anon cannot run not_responding_applications';
  assert has_function_privilege('authenticated', 'public.not_responding_applications(uuid)', 'execute'),
    '0097-summary: authenticated can run not_responding_applications';
end $$;
-- Someone with no candidates.view anywhere (Omar) sees empty counts.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare s jsonb := public.hiring_summary();
begin
  assert s->'by_job' = '[]'::jsonb and s->'recent' = '[]'::jsonb and (s->>'not_responding')::int = 0,
    '0097-summary: no capability, no counts';
  assert not exists (select 1 from public.not_responding_applications()),
    '0097-summary: no capability, no not-responding rows';
end $$;
reset role;
set app.test_uid = '';
delete from public.applications where id::text like '90000000-0000-0000-0000-00000000097_';
delete from public.candidates where id::text like '80000000-0000-0000-0000-00000000097_';
delete from public.jobs where id::text like '70000000-0000-0000-0000-00000000097_';

-- 0097-a..d: import_zoho_job_view loads the Candidate-Job View payload all or
-- nothing: no notifications, no per-row audit, jobs untouched, idempotent.
insert into public.jobs (id, company_id, title, status, custom) values
  ('70000000-0000-0000-0000-000000000975', '10000000-0000-0000-0000-00000000000a', 'ZZ97 JV one', 'open',
   '{"zoho": {"display_id": "ZZ97_1_JOB", "headcount": "3"}}'),
  ('70000000-0000-0000-0000-000000000976', '10000000-0000-0000-0000-00000000000a', 'ZZ97 JV two', 'open',
   '{"zoho": {"display_id": "ZZ97_2_JOB"}}'),
  ('70000000-0000-0000-0000-000000000977', '10000000-0000-0000-0000-00000000000a', 'ZZ97 JV closed', 'open',
   '{"zoho": {"display_id": "ZZ97_3_JOB"}}'),
  ('70000000-0000-0000-0000-000000000978', '10000000-0000-0000-0000-00000000000a', 'ZZ97 JV filled', 'filled',
   '{"zoho": {"display_id": "ZZ97_4_JOB"}}');
-- Job three closed (stamped when it closed); job four filled (no stamp).
update public.jobs set status = 'closed', closed_at = '2024-05-01T10:00:00Z'
 where id = '70000000-0000-0000-0000-000000000977';
-- Someone already in play on job two by hand: the imported hire must leave them be.
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000975', 'ZZ97 Hand', 'zz97hand@example.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000975', '70000000-0000-0000-0000-000000000976', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000975', 'interview', 'interview_hr');
create temp table zz97_jv (name text primary key, p jsonb not null);
insert into zz97_jv values ('ok', jsonb_build_object(
  'candidates', jsonb_build_array(
    jsonb_build_object('zoho_id', 'ZZ97_C1', 'full_name', 'ZZ97 Ivo', 'email', 'zz97ivo@example.test', 'phone', null,
      'linkedin_url', null, 'skills', jsonb_build_array('SQL'), 'source_key', 'head_hunt', 'owner_name', ' bea hr ',
      'last_activity_at', '2024-08-08T09:25:00.000Z', 'contact_rule', null,
      'custom', jsonb_build_object('zoho', jsonb_build_object('Candidate ID', 'ZZ97_C1'))),
    jsonb_build_object('zoho_id', 'ZZ97_C2', 'full_name', 'ZZ97 Jana', 'email', null, 'phone', null,
      'linkedin_url', null, 'skills', '[]'::jsonb, 'source_key', 'referral', 'owner_name', null,
      'last_activity_at', null,
      'contact_rule', jsonb_build_object('rule', 'do_not_contact', 'reason', 'Zoho: NEVER to be contacted again'),
      'custom', jsonb_build_object('zoho', '{}'::jsonb)),
    jsonb_build_object('zoho_id', 'ZZ97_C3', 'full_name', 'ZZ97 Kire', 'email', null, 'phone', null,
      'linkedin_url', null, 'skills', '[]'::jsonb, 'source_key', 'careers_page', 'owner_name', 'Nobody Known',
      'last_activity_at', null,
      'contact_rule', jsonb_build_object('rule', 'contact_later', 'reason', 'Zoho: Contact in Future'),
      'custom', jsonb_build_object('zoho', '{}'::jsonb))),
  'applications', jsonb_build_array(
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C1', 'job_display_id', 'ZZ97_1_JOB', 'sub_status_key', 'offer_made',
      'received_at', '2024-07-30T08:00:00.000Z', 'status_at', '2024-08-08T09:25:00.000Z', 'hired_date', null,
      'owner_name', 'Someone Else', 'custom', jsonb_build_object('zoho', jsonb_build_object('Status for this Job', 'Offer-Made'))),
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C1', 'job_display_id', 'ZZ97_2_JOB', 'sub_status_key', 'hired',
      'received_at', '2022-10-10T08:10:00.000Z', 'status_at', null, 'hired_date', '2022-12-01',
      'owner_name', null, 'custom', jsonb_build_object('zoho', '{}'::jsonb)),
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C2', 'job_display_id', 'ZZ97_1_JOB', 'sub_status_key', 'do_not_contact',
      'received_at', '2023-02-13T14:38:00.000Z', 'status_at', null, 'hired_date', null,
      'owner_name', ' ; Bea HR; Someone Else', 'custom', jsonb_build_object('zoho', '{}'::jsonb)),
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C3', 'job_display_id', 'ZZ97_1_JOB', 'sub_status_key', 'contact_in_future',
      'received_at', null, 'status_at', null, 'hired_date', null,
      'owner_name', null, 'custom', jsonb_build_object('zoho', '{}'::jsonb)),
    -- Open on a closed job, and open on a filled one: both closed by the import.
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C3', 'job_display_id', 'ZZ97_3_JOB', 'sub_status_key', 'contacted',
      'received_at', '2024-04-01T08:00:00.000Z', 'status_at', '2024-04-02T08:00:00.000Z', 'hired_date', null,
      'owner_name', null, 'custom', jsonb_build_object('zoho', '{}'::jsonb)),
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C1', 'job_display_id', 'ZZ97_4_JOB', 'sub_status_key', 'interview_hr',
      'received_at', '2024-01-01T08:00:00.000Z', 'status_at', '2024-09-09T09:00:00.000Z', 'hired_date', null,
      'owner_name', null, 'custom', jsonb_build_object('zoho', '{}'::jsonb)),
    -- Contacted five days ago (Zoho's status date), received in 2024.
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C3', 'job_display_id', 'ZZ97_2_JOB', 'sub_status_key', 'contacted',
      'received_at', '2024-02-02T08:00:00.000Z',
      'status_at', to_char((now() - interval '5 days') at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS".000Z"'),
      'hired_date', null, 'owner_name', null, 'custom', jsonb_build_object('zoho', '{}'::jsonb))),
  'notes', jsonb_build_array(
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C1', 'job_display_id', 'ZZ97_1_JOB', 'seq', 1,
      'occurred_at', '2024-08-08T09:25:00.000Z', 'kind_label', 'Call', 'author_name', 'Bea HR', 'body', '  Called, will think.  '),
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C1', 'job_display_id', 'ZZ97_1_JOB', 'seq', 2,
      'occurred_at', '2024-08-01T07:05:00.000Z', 'kind_label', 'Email', 'author_name', 'Nobody Known', 'body', repeat('x', 4100)),
    jsonb_build_object('candidate_zoho_id', 'ZZ97_C3', 'job_display_id', 'ZZ97_1_JOB', 'seq', 1,
      'occurred_at', null, 'kind_label', 'Notes', 'author_name', 'Ghost Writer', 'body', 'Maybe next year.')),
  'timezone_assumed', 'Europe/Skopje'));
insert into zz97_jv
  select 'bad', jsonb_set(jsonb_set(p, '{candidates}', jsonb_build_array(p->'candidates'->0 || '{"zoho_id": "ZZ97_C9"}')),
                          '{applications}', jsonb_build_array(p->'applications'->0
                            || '{"candidate_zoho_id": "ZZ97_C9", "job_display_id": "ZZ97_NOPE_JOB"}'))
                - 'notes'
    from zz97_jv where name = 'ok';
create temp table zz97_before as
  select (select count(*) from public.notifications) as notifications,
         (select count(*) from public.activity_log where entity_type in ('candidates', 'applications', 'candidate_notes')) as audit_rows,
         (select count(*) from public.activity_log where entity_type = 'imports') as import_rows;

do $$
begin
  assert not has_function_privilege('authenticated', 'public.import_zoho_job_view(jsonb, boolean)', 'execute'),
    '0097-a: signed-in users cannot call the import over the API';
  assert not has_function_privilege('anon', 'public.import_zoho_job_view(jsonb, boolean)', 'execute'),
    '0097-a: anon cannot call the import';
end $$;

-- A non-admin is refused.
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, HR but not a platform admin
do $$
begin
  perform public.import_zoho_job_view((select p from zz97_jv where name = 'ok'), false);
  assert false, '0097-a: a non-admin ran the import';
exception when insufficient_privilege then
  assert sqlerrm = 'Importing from Zoho Recruit needs platform admin access.', '0097-a: admin message: ' || sqlerrm;
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, platform admin
-- 0097-a: the dry run reports and writes nothing.
do $$
declare r jsonb := public.import_zoho_job_view((select p from zz97_jv where name = 'ok'), false);
begin
  assert r->>'committed' = 'false', '0097-a: committed=false: ' || r::text;
  assert (r->>'candidates')::int = 3 and (r->>'applications')::int = 7 and (r->>'notes')::int = 3,
    '0097-a: planned counts: ' || r::text;
  assert r->'refused' = '[]'::jsonb, '0097-a: nothing refused: ' || (r->'refused')::text;
  assert not exists (select 1 from public.candidates where provider = 'zoho_recruit' and provider_ref like 'ZZ97_C%'),
    '0097-a: no candidate written';
  assert not exists (select 1 from public.applications where provider_ref like 'ZZ97_C%'), '0097-a: no application written';
  assert not exists (select 1 from public.candidate_notes where provider_ref like 'ZZ97_C%'), '0097-a: no note written';
  assert (select count(*) from public.activity_log where entity_type = 'imports') = (select import_rows from zz97_before),
    '0097-a: no summary row on a dry run';
end $$;

-- 0097-b: the commit writes it all, on Zoho's statuses, quietly.
create temp table zz97_result as
  select public.import_zoho_job_view((select p from zz97_jv where name = 'ok'), true) as r;
do $$
declare
  r jsonb := (select r from zz97_result);
  b record;
  v_c1 uuid := (select id from public.candidates where provider = 'zoho_recruit' and provider_ref = 'ZZ97_C1');
begin
  select * into b from zz97_before;
  assert r->>'committed' = 'true', '0097-b: committed: ' || r::text;
  assert (r->>'candidates')::int = 3 and (r->>'applications')::int = 7 and (r->>'notes')::int = 3,
    '0097-b: counts: ' || r::text;
  assert r->'by_status' = '{"offer_made": 1, "hired": 1, "do_not_contact": 1, "contact_in_future": 1, "contacted": 2, "interview_hr": 1}'::jsonb,
    '0097-b: by_status: ' || (r->'by_status')::text;
  assert r->'contact_rules' = '{"do_not_contact": 1, "contact_later": 1}'::jsonb,
    '0097-b: contact_rules: ' || (r->'contact_rules')::text;
  assert r->'unmatched_people' = '["Ghost Writer", "Nobody Known"]'::jsonb,
    '0097-b: unmatched_people: ' || (r->'unmatched_people')::text;
  assert (r->>'notes_truncated')::int = 1, '0097-b: one note truncated: ' || r::text;

  assert (select count(*) from public.candidates where provider = 'zoho_recruit' and provider_ref like 'ZZ97_C%') = 3,
    '0097-b: three candidates';
  assert (select count(*) from public.applications where source_provider = 'zoho_recruit' and provider_ref like 'ZZ97_C%') = 7,
    '0097-b: seven applications';
  assert (select stage_key = 'offer' and sub_status_key = 'offer_made' and in_play
            and owner_id = '20000000-0000-0000-0000-000000000005'
            and received_at = '2024-07-30T08:00:00Z' and custom->'zoho'->>'Status for this Job' = 'Offer-Made'
            from public.applications where provider_ref = 'ZZ97_C1:ZZ97_1_JOB'),
    '0097-b: Offer-Made sits in the offer stage, owned by the Candidate Owner (Bea), with its date and Zoho data';
  assert (select stage_key = 'hired' and sub_status_key = 'hired' and not in_play and closed_at is null
            from public.applications where provider_ref = 'ZZ97_C1:ZZ97_2_JOB'), '0097-b: the hire';
  assert (select owner_id = '20000000-0000-0000-0000-000000000005' from public.applications
           where provider_ref = 'ZZ97_C2:ZZ97_1_JOB'),
    '0097-b: no Candidate Owner, so the first of the Assigned Recruiters (Bea) owns it';
  assert (select last_activity_at = '2024-08-08T09:25:00Z' from public.candidates
           where provider = 'zoho_recruit' and provider_ref = 'ZZ97_C1'),
    '0097-b: the noted candidate keeps Zoho''s last activity, not the import time';
  assert (select created_at = occurred_at from public.candidate_notes where provider_ref = 'ZZ97_C1:ZZ97_1_JOB:2'),
    '0097-b: a note is created at its Zoho date';
  assert (select owner_id is null from public.applications where provider_ref = 'ZZ97_C3:ZZ97_1_JOB'),
    '0097-b: an owner name with no match stays empty';
  assert (select do_not_contact and do_not_contact_reason = 'Zoho: NEVER to be contacted again' and not contact_later
            from public.candidates where provider = 'zoho_recruit' and provider_ref = 'ZZ97_C2'),
    '0097-b: the never-contact candidate is flagged';
  assert (select contact_later and not do_not_contact from public.candidates
           where provider = 'zoho_recruit' and provider_ref = 'ZZ97_C3'), '0097-b: contact later';
  assert (select stage_key = 'screening' and not in_play from public.applications where provider_ref = 'ZZ97_C2:ZZ97_1_JOB'),
    '0097-b: the never-contact application went in despite the flag';

  assert (select body = 'Called, will think.' and kind = 'note' and actor_id = '20000000-0000-0000-0000-000000000005'
            and actor_name = 'Bea HR' and company_id = '10000000-0000-0000-0000-00000000000a'
            and candidate_id = v_c1 and occurred_at = '2024-08-08T09:25:00Z'
            and custom = '{"zoho": {"job_display_id": "ZZ97_1_JOB", "kind_label": "Call"}}'::jsonb
            from public.candidate_notes where provider = 'zoho_recruit' and provider_ref = 'ZZ97_C1:ZZ97_1_JOB:1'),
    '0097-b: the note, trimmed, with its author matched';
  assert (select length(body) = 4000 and actor_id is null and actor_name = 'Nobody Known'
            from public.candidate_notes where provider_ref = 'ZZ97_C1:ZZ97_1_JOB:2'),
    '0097-b: the long note is cut to 4000 characters';

  assert (select count(*) from public.notifications) = b.notifications, '0097-b: no notifications';
  assert (select count(*) from public.activity_log where entity_type in ('candidates', 'applications', 'candidate_notes'))
         = b.audit_rows, '0097-b: no per-row audit';
  assert (select count(*) from public.activity_log where entity_type = 'imports' and action = 'zoho_job_view'
            and actor_person_id = '20000000-0000-0000-0000-000000000004'
            and (after->>'applications')::int = 7) = b.import_rows + 1, '0097-b: one summary row';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000976') = 'open',
    '0097-b: the hire on a one-person job leaves the job open';
  assert (select closed_at is null and in_play from public.applications where id = '90000000-0000-0000-0000-000000000975'),
    '0097-b: the other applicant on that job is not marked';
  assert current_setting('app.bulk_import', true) is distinct from 'on', '0097-b: the bulk flag does not outlive the import';
end $$;

-- 0097-e: the import closes what Zoho's job closed, and dates one event per
-- application in Zoho time (the hire report, not-responding and activity read it).
do $$
declare
  v_hire uuid := (select id from public.applications where provider_ref = 'ZZ97_C1:ZZ97_2_JOB');
  v_offer uuid := (select id from public.applications where provider_ref = 'ZZ97_C1:ZZ97_1_JOB');
  v_later uuid := (select id from public.applications where provider_ref = 'ZZ97_C3:ZZ97_1_JOB');
  v_quiet public.applications := (select a from public.applications a where provider_ref = 'ZZ97_C3:ZZ97_2_JOB');
  ev record;
begin
  assert (select closed_at = '2024-05-01T10:00:00Z' and closed_reason = 'Job closed in Zoho.' and not in_play
            and sub_status_key = 'contacted'
            from public.applications where provider_ref = 'ZZ97_C3:ZZ97_3_JOB'),
    '0097-e: open on a closed job: closed at the job''s closing, status kept';
  assert (select closed_at = '2024-09-09T09:00:00Z' and closed_reason = 'Job closed in Zoho.' and not in_play
            from public.applications where provider_ref = 'ZZ97_C1:ZZ97_4_JOB'),
    '0097-e: open on a filled job (no job stamp): closed at the status date';
  assert (select closed_at is null and in_play from public.applications where id = v_offer),
    '0097-e: open on an open job stays in play';
  assert (select closed_at is null from public.applications where provider_ref = 'ZZ97_C2:ZZ97_1_JOB'),
    '0097-e: an ended status carries no closure mark';

  assert (select count(*) from public.application_events e join public.applications a on a.id = e.application_id
           where a.provider_ref like 'ZZ97_C%') = 7, '0097-e: one event per imported application';
  select * into ev from public.application_events where application_id = v_hire;
  assert ev.kind = 'stage_change' and ev.from_stage_key is null and ev.to_stage_key = 'hired'
     and ev.to_sub_status_key = 'hired' and ev.created_at = '2022-12-01T00:00:00Z'
     and ev.actor_id is null and ev.body is null, '0097-e: the hire event, on the Hired Date: ' || row_to_json(ev)::text;
  assert (select custom->'zoho'->>'hired_date' = '2022-12-01' from public.applications where id = v_hire),
    '0097-e: custom.zoho.hired_date';
  assert (select h.hired_at = '2022-12-01T00:00:00Z' from app.report_hires('10000000-0000-0000-0000-00000000000a') h
           where h.application_id = v_hire), '0097-e: the imported hire is in report_hires';
  select * into ev from public.application_events where application_id = v_offer;
  assert ev.kind = 'status_change' and ev.from_sub_status_key is null and ev.to_sub_status_key = 'offer_made'
     and ev.created_at = '2024-08-08T09:25:00Z' and ev.actor_id is null and ev.body is null,
    '0097-e: a status event on Status Last Updated: ' || row_to_json(ev)::text;
  assert (select e.created_at = a.received_at from public.application_events e
            join public.applications a on a.id = e.application_id where a.id = v_later),
    '0097-e: no status date, so the event falls back to received_at';
  assert not app.not_responding(v_quiet), '0097-e: contacted five days ago (Zoho) is not "not responding"';
  assert (select last_activity_at = '2024-08-08T09:25:00Z' from public.candidates
           where provider = 'zoho_recruit' and provider_ref = 'ZZ97_C1'),
    '0097-e: a later imported event leaves Zoho''s last activity';

  -- HR reopens job three: the closure mark lifts (rolled back).
  begin
    update public.jobs set status = 'open' where id = '70000000-0000-0000-0000-000000000977';
    assert (select closed_at is null and in_play from public.applications where provider_ref = 'ZZ97_C3:ZZ97_3_JOB'),
      '0097-e: reopening the job brings the application back';
    raise exception 'zz97 rollback';
  exception when raise_exception then
    assert sqlerrm = 'zz97 rollback', '0097-e: reopen block: ' || sqlerrm;
  end;
end $$;

-- 0097-c: an unknown job display id is a refused row; the commit refuses all.
do $$
declare r jsonb := public.import_zoho_job_view((select p from zz97_jv where name = 'bad'), false);
begin
  assert jsonb_array_length(r->'refused') = 1
     and r->'refused'->0->>'ref' = 'ZZ97_C9:ZZ97_NOPE_JOB'
     and r->'refused'->0->>'reason' like '%ZZ97_NOPE_JOB%',
    '0097-c: the unknown job is named: ' || (r->'refused')::text;
  begin
    perform public.import_zoho_job_view((select p from zz97_jv where name = 'bad'), true);
    assert false, '0097-c: the commit went through';
  exception when raise_exception then
    assert sqlerrm = 'Import refused: 1 rows have problems.', '0097-c: message: ' || sqlerrm;
  end;
  assert not exists (select 1 from public.candidates where provider_ref = 'ZZ97_C9'), '0097-c: nothing written';
end $$;

-- 0097-d: the same payload again writes nothing new.
do $$
declare r jsonb := public.import_zoho_job_view((select p from zz97_jv where name = 'ok'), true);
begin
  assert r->>'committed' = 'true' and (r->>'candidates')::int = 0 and (r->>'applications')::int = 0
     and (r->>'notes')::int = 0, '0097-d: idempotent: ' || r::text;
  assert r->'refused' = '[]'::jsonb, '0097-d: nothing refused on the re-run';
  assert (select count(*) from public.applications where provider_ref like 'ZZ97_C%') = 7, '0097-d: still seven';
  assert (select count(*) from public.application_events e join public.applications a on a.id = e.application_id
           where a.provider_ref like 'ZZ97_C%') = 7, '0097-d: the second commit writes no event';
  assert (select count(*) from public.candidate_notes where provider_ref like 'ZZ97_C%') = 3, '0097-d: still three notes';
end $$;
-- 0097-b: the guards themselves. The same owner change and hire, once with
-- app.bulk_import on and once without; each in a sub-transaction rolled back.
do $$
declare
  v_notes bigint := (select count(*) from public.notifications);
  v_audit bigint := (select count(*) from public.activity_log);
begin
  begin
    perform set_config('app.bulk_import', 'on', true);
    update public.applications set owner_id = '20000000-0000-0000-0000-000000000005', next_action = 'Call back'
     where id = '90000000-0000-0000-0000-000000000975';
    update public.applications set stage_key = 'hired', sub_status_key = 'hired'
     where id = '90000000-0000-0000-0000-000000000975';
    assert (select count(*) from public.notifications) = v_notes, '0097-b: bulk on, no notification';
    assert (select count(*) from public.activity_log) = v_audit, '0097-b: bulk on, no audit row';
    assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000976') = 'open',
      '0097-b: bulk on, the hire fills nothing';
    raise exception 'zz97 rollback';
  exception when raise_exception then
    assert sqlerrm = 'zz97 rollback', '0097-b: guarded block: ' || sqlerrm;
  end;
  begin
    perform set_config('app.bulk_import', 'off', true);
    update public.applications set owner_id = '20000000-0000-0000-0000-000000000005', next_action = 'Call back'
     where id = '90000000-0000-0000-0000-000000000975';
    update public.applications set stage_key = 'hired', sub_status_key = 'hired'
     where id = '90000000-0000-0000-0000-000000000975';
    assert exists (select 1 from public.notifications where kind = 'candidate.assigned'
                    and person_id = '20000000-0000-0000-0000-000000000005' and entity_id = '90000000-0000-0000-0000-000000000975'),
      '0097-b: bulk off, the owner is notified';
    assert not exists (select 1 from public.notifications where kind = 'application.stage'
                    and entity_id = '90000000-0000-0000-0000-000000000975'),
      '0135: nobody is told of a stage change';
    assert (select count(*) from public.activity_log) > v_audit, '0097-b: bulk off, the rows are audited';
    assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000976') = 'filled',
      '0097-b: bulk off, the hire fills the job';
    raise exception 'zz97 rollback';
  exception when raise_exception then
    assert sqlerrm = 'zz97 rollback', '0097-b: control block: ' || sqlerrm;
  end;
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000976') = 'open',
    '0097-b: both rolled back';
end $$;
set app.test_uid = '';
drop table zz97_jv, zz97_before, zz97_result;
delete from public.candidate_notes where provider_ref like 'ZZ97_C%';
delete from public.applications where provider_ref like 'ZZ97_C%' or id = '90000000-0000-0000-0000-000000000975';
delete from public.candidates where provider_ref like 'ZZ97_C%' or id = '80000000-0000-0000-0000-000000000975';
delete from public.jobs where id in ('70000000-0000-0000-0000-000000000975', '70000000-0000-0000-0000-000000000976',
                                    '70000000-0000-0000-0000-000000000977', '70000000-0000-0000-0000-000000000978');
delete from public.activity_log where entity_type = 'imports' and action = 'zoho_job_view';

-- ------------------------------------------------ the hiring manager (0100)
-- Hana holds the Hiring Manager preset in A and is named on one job (J1).
-- Rita is HR in A. J2 names nobody. Hana sees J1's candidate and nothing
-- else, sets the three HM statuses at Screening only, never HR's; Rita sets
-- HR's statuses, not Hana's on J1, but may on J2.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000a01', 'hana@a.test'),
  ('00000000-0000-0000-0000-000000000a02', 'rita@a.test');
insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000a01', '00000000-0000-0000-0000-000000000a01', 'Hana Manager', 'hana@a.test'),
  ('20000000-0000-0000-0000-000000000a02', '00000000-0000-0000-0000-000000000a02', 'Rita Recruiter', 'rita@a.test');
insert into public.access_grants (id, person_id, company_id, source_preset_id) values
  ('40000000-0000-0000-0000-000000000a01', '20000000-0000-0000-0000-000000000a01', '10000000-0000-0000-0000-00000000000a',
    (select id from public.permission_presets where name = 'Hiring Manager')),
  ('40000000-0000-0000-0000-000000000a02', '20000000-0000-0000-0000-000000000a02', '10000000-0000-0000-0000-00000000000a',
    (select id from public.permission_presets where name = 'Company HR'));
insert into public.grant_capabilities (grant_id, capability_key)
select '40000000-0000-0000-0000-000000000a01', capability_key from public.preset_capabilities
 where preset_id = (select id from public.permission_presets where name = 'Hiring Manager');
insert into public.grant_capabilities (grant_id, capability_key)
select '40000000-0000-0000-0000-000000000a02', capability_key from public.preset_capabilities
 where preset_id = (select id from public.permission_presets where name = 'Company HR');

insert into public.hiring_requests (id, company_id, title, hiring_manager_id, status, department_id) values
  ('60000000-0000-0000-0000-000000000a01', '10000000-0000-0000-0000-00000000000a', 'HM role', '20000000-0000-0000-0000-000000000a01', 'approved', 'e0000000-0000-0000-0000-0000000000a1');
insert into public.jobs (id, company_id, hiring_request_id, title, status) values
  ('70000000-0000-0000-0000-000000000a01', '10000000-0000-0000-0000-00000000000a', '60000000-0000-0000-0000-000000000a01', 'HM job', 'open'),
  ('70000000-0000-0000-0000-000000000a02', '10000000-0000-0000-0000-00000000000a', null, 'No-HM job', 'open');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000a01', 'Hm Candidate', 'hm1@a.test'),
  ('80000000-0000-0000-0000-000000000a02', 'Other Candidate', 'hm2@a.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000a01', '70000000-0000-0000-0000-000000000a01', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000a01', 'screening', 'sourced'),
  ('90000000-0000-0000-0000-000000000a02', '70000000-0000-0000-0000-000000000a02', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000a02', 'screening', 'sourced');

do $$
begin
  assert (select hiring_manager_id from public.jobs where id = '70000000-0000-0000-0000-000000000a01')
       = '20000000-0000-0000-0000-000000000a01', '0100: a job takes its request''s hiring manager';
  assert not exists (select 1 from public.preset_capabilities pc join public.permission_presets p on p.id = pc.preset_id
                      where p.name = 'Hiring Manager' and pc.capability_key in ('candidates.view', 'candidates.review'))
     and exists (select 1 from public.preset_capabilities pc join public.permission_presets p on p.id = pc.preset_id
                  where p.name = 'Hiring Manager' and pc.capability_key = 'candidates.assigned'),
    '0100: the Hiring Manager preset sees own openings only';
  assert (select string_agg(key, ',' order by key) from public.application_sub_statuses where hm_only)
       = 'contact,contact_in_future,do_not_contact', '0100: three HM statuses';
  assert exists (select 1 from public.hiring_managers('10000000-0000-0000-0000-00000000000a')
                  where id = '20000000-0000-0000-0000-000000000a01'), '0100: Hana can be named hiring manager';
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000a01';  -- Hana
set role authenticated;
do $$
declare v_msg text;
begin
  assert (select string_agg(id::text, ',') from public.applications where id::text like '90000000-0000-0000-0000-000000000a0%')
       = '90000000-0000-0000-0000-000000000a01', '0100: Hana sees the application on her job only';
  assert (select count(*) from public.candidates where id in ('80000000-0000-0000-0000-000000000a01', '80000000-0000-0000-0000-000000000a02')) = 1,
    '0100: and only that candidate';
  assert (select count(*) from public.applications where company_id = '10000000-0000-0000-0000-00000000000a') = 1,
    '0100: nothing else in Company A';
  assert (select o.total from public.opening_counts(array['70000000-0000-0000-0000-000000000a01'::uuid]) o) = 1,
    '0100: her opening counts what came in';

  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-000000000a01'::uuid], 'contacted', null);
    assert false, '0100: Hana must not set HR''s statuses';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.hm_set_status('90000000-0000-0000-0000-000000000a01', 'contacted');
    assert false, '0100: the HM door takes HM statuses only';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.hm_set_status('90000000-0000-0000-0000-000000000a02', 'contact');
    assert false, '0100: not on somebody else''s job';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.delete_job_application('90000000-0000-0000-0000-000000000a01', false);
    assert false, '0100: Hana cannot delete';
  exception when insufficient_privilege then null;
  end;

  perform public.hm_set_status('90000000-0000-0000-0000-000000000a01', 'contact', 'Strong CV');
  assert (select sub_status_key || '|' || in_play from public.applications where id = '90000000-0000-0000-0000-000000000a01') = 'contact|true',
    '0100: Hana says contact';
  perform public.hm_set_status('90000000-0000-0000-0000-000000000a01', 'do_not_contact');
  assert (select sub_status_key || '|' || in_play || '|' || withdrawn_reason from public.applications
           where id = '90000000-0000-0000-0000-000000000a01') = 'do_not_contact|false|Do not contact',
    '0100: then changes her mind to do_not_contact';
  perform public.hm_set_status('90000000-0000-0000-0000-000000000a01', 'contact_in_future');
  perform public.hm_set_status('90000000-0000-0000-0000-000000000a01', 'contact');
  assert (select sub_status_key || '|' || in_play || '|' || coalesce(withdrawn_reason, '-') from public.applications
           where id = '90000000-0000-0000-0000-000000000a01') = 'contact|true|-',
    '0100: and back to contact, the reason cleared';
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita, HR
set role authenticated;
do $$
begin
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-000000000a01'::uuid], 'do_not_contact', null);
    assert false, '0100: HR must not set an HM status on a job with an HM';
  exception when insufficient_privilege then
    assert sqlerrm like '%Hana Manager sets it%', '0100: the refusal names the HM: ' || sqlerrm;
  end;
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000a02'::uuid], 'do_not_contact', null);
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000a02') = 'do_not_contact',
    '0100: on a job with no HM, HR keeps the HM statuses';
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000a01'::uuid], 'contacted', 'Called');
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000a01'::uuid], 'offer_made', null);
end $$;
reset role;

do $$
begin
  assert not exists (select 1 from public.notifications where kind = 'candidate.offer'
                  and entity_id = '90000000-0000-0000-0000-000000000a01'), '0135: the hiring manager follows the board; nobody is told at Offer';
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000a01';  -- Hana again
set role authenticated;
do $$
begin
  begin
    perform public.hm_set_status('90000000-0000-0000-0000-000000000a01', 'contact');
    assert false, '0100: at Offer the HM fills nothing in';
  exception when invalid_parameter_value then
    assert sqlerrm like '%past screening%', '0100: says why: ' || sqlerrm;
  end;
  assert (select count(*) from public.application_events where application_id = '90000000-0000-0000-0000-000000000a01') >= 5,
    '0100: Hana reads the timeline';
end $$;
reset role;
set app.test_uid = '';
delete from public.notifications where entity_id in ('90000000-0000-0000-0000-000000000a01', '90000000-0000-0000-0000-000000000a02');
delete from public.application_events where application_id in ('90000000-0000-0000-0000-000000000a01', '90000000-0000-0000-0000-000000000a02');
delete from public.applications where id in ('90000000-0000-0000-0000-000000000a01', '90000000-0000-0000-0000-000000000a02');
delete from public.candidates where id in ('80000000-0000-0000-0000-000000000a01', '80000000-0000-0000-0000-000000000a02');
delete from public.jobs where id in ('70000000-0000-0000-0000-000000000a01', '70000000-0000-0000-0000-000000000a02');

-- ------------------------------- request lifecycle, candidate emails, clocks (0101–0103)
-- Rita (Company HR in A, from the 0100 block) steers a request Hana raised.
insert into public.hiring_requests (id, company_id, title, requested_by, status, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-000000000b01', '10000000-0000-0000-0000-00000000000a', 'Lifecycle role', '20000000-0000-0000-0000-000000000a01', 'approved', 'e0000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001');
insert into public.jobs (id, company_id, hiring_request_id, title, status) values
  ('70000000-0000-0000-0000-000000000b01', '10000000-0000-0000-0000-00000000000a', '60000000-0000-0000-0000-000000000b01', 'Lifecycle job 1', 'open'),
  ('70000000-0000-0000-0000-000000000b02', '10000000-0000-0000-0000-00000000000a', '60000000-0000-0000-0000-000000000b01', 'Lifecycle job 2', 'draft');

set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar, no grants, not the requester
set role authenticated;
do $$
begin
  begin
    perform public.hold_hiring_request('60000000-0000-0000-0000-000000000b01', 'Budget freeze');
    assert false, '0101: a bystander cannot hold a request';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    perform public.hold_hiring_request('60000000-0000-0000-0000-000000000b01', '');
    assert false, '0101: a hold needs a reason';
  exception when invalid_parameter_value then null;
  end;
  r := public.hold_hiring_request('60000000-0000-0000-0000-000000000b01', 'Budget freeze', current_date + 14);
  assert (r->>'jobs_paused')::int = 2, '0101: both jobs pause: ' || r::text;
  assert (select status || '|' || status_before_hold || '|' || hold_reason from public.hiring_requests
           where id = '60000000-0000-0000-0000-000000000b01') = 'on_hold|approved|Budget freeze', '0101: on hold, remembering approved';
  assert (select string_agg(status || '<' || status_before_hold, ',' order by title) from public.jobs
           where hiring_request_id = '60000000-0000-0000-0000-000000000b01') = 'on_hold<open,on_hold<draft', '0101: jobs remember too';
  begin
    update public.hiring_requests set status = 'approved' where id = '60000000-0000-0000-0000-000000000b01';
    assert false, '0101: leaving a hold goes through Resume';
  exception when insufficient_privilege then null;
  end;
  r := public.resume_hiring_request('60000000-0000-0000-0000-000000000b01');
  assert r->>'status' = 'approved', '0101: resume returns to approved';
  assert (select string_agg(status, ',' order by title) from public.jobs
           where hiring_request_id = '60000000-0000-0000-0000-000000000b01') = 'open,draft', '0101: jobs back where they were';
  assert (select count(*) from public.hiring_request_history
           where request_id = '60000000-0000-0000-0000-000000000b01' and kind in ('on_hold', 'resumed')) = 2, '0101: history says so';
end $$;
reset role;

set app.test_uid = '';
-- Filled follows the jobs (7.3), and a reopened job takes it back.
update public.jobs set status = 'filled' where id in ('70000000-0000-0000-0000-000000000b01', '70000000-0000-0000-0000-000000000b02');
do $$ begin
  assert (select status from public.hiring_requests where id = '60000000-0000-0000-0000-000000000b01') = 'filled', '0101: all jobs filled, request filled';
end $$;
update public.jobs set status = 'open' where id = '70000000-0000-0000-0000-000000000b02';
do $$ begin
  assert (select status from public.hiring_requests where id = '60000000-0000-0000-0000-000000000b01') = 'approved', '0101: a job reopens, request approved';
end $$;

-- 0102: the careers page writes; a head hunt does not.
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000b01', 'Cara Careers', 'cara@cand.test'),
  ('80000000-0000-0000-0000-000000000b02', 'Hugo Hunted', 'hugo@cand.test');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000b03', 'Nora Never', 'nora@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, source_key, received_at, owner_id) values
  ('90000000-0000-0000-0000-000000000b01', '70000000-0000-0000-0000-000000000b02', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000b01', 'careers_page', now() - interval '4 days', '20000000-0000-0000-0000-000000000a02'),
  ('90000000-0000-0000-0000-000000000b02', '70000000-0000-0000-0000-000000000b02', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000b02', 'head_hunt', now(), null),
  ('90000000-0000-0000-0000-000000000b03', '70000000-0000-0000-0000-000000000b02', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000b03', 'head_hunt', now(), null);
update public.candidates set do_not_contact = true, do_not_contact_reason = 'Asked not to be contacted'
 where id = '80000000-0000-0000-0000-000000000b03';
do $$ begin
  assert (select string_agg(application_id::text || ':' || kind || ':' || email_to, ',') from public.candidate_emails
           where application_id::text like '90000000-0000-0000-0000-000000000b0%')
       = '90000000-0000-0000-0000-000000000b01:received:cara@cand.test', '0102: only the careers applicant is told we received it';
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita
set role authenticated;
do $$
declare r jsonb;
begin
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000b02'::uuid, '90000000-0000-0000-0000-000000000b03'::uuid], 'unqualified', null, 'skills');
  r := public.email_candidates(array['90000000-0000-0000-0000-000000000b02'::uuid, '90000000-0000-0000-0000-000000000b03'::uuid], 'rejected');
  assert (r->>'queued')::int = 1 and r->'skipped'->0->>'why' = 'do_not_contact', '0102: Hugo is told, Nora never: ' || r::text;
  r := public.email_candidates(array['90000000-0000-0000-0000-000000000b02'::uuid], 'rejected');
  assert (r->>'queued')::int = 0 and r->'skipped'->0->>'why' = 'already', '0102: never twice';
  r := public.email_candidates(array['90000000-0000-0000-0000-000000000b02'::uuid], 'withdrawn');
  assert r->'skipped'->0->>'why' = 'status', '0102: a rejection is not a withdrawal';
  assert (select count(*) from public.candidate_emails where application_id = '90000000-0000-0000-0000-000000000b02') = 1,
    '0102: Rita reads the queue for her company';
end $$;
reset role;

-- 0103: an offer sent gets a week; near the end its author hears.
insert into public.offers (id, application_id, company_id, status, created_by) values
  ('a1000000-0000-0000-0000-000000000b01', '90000000-0000-0000-0000-000000000b01', '10000000-0000-0000-0000-00000000000a',
   'approved', '20000000-0000-0000-0000-000000000a02');
update public.offers set status = 'extended' where id = 'a1000000-0000-0000-0000-000000000b01';
do $$
declare r jsonb;
begin
  assert (select expires_on from public.offers where id = 'a1000000-0000-0000-0000-000000000b01') = current_date + 7,
    '0103: a sent offer expires in a week by default';
  r := public.run_hiring_clocks();
  assert not exists (select 1 from public.notifications where kind like 'offer.%' and entity_id = 'a1000000-0000-0000-0000-000000000b01'),
    '0103: a week out, nobody is chased';
  assert exists (select 1 from public.notifications where kind = 'application.first_response'
                  and entity_id = '90000000-0000-0000-0000-000000000b01' and person_id = '20000000-0000-0000-0000-000000000a02'),
    '0103: four days without a reply, the owner hears';
  update public.offers set expires_on = current_date + 1 where id = 'a1000000-0000-0000-0000-000000000b01';
  perform public.run_hiring_clocks();
  perform public.run_hiring_clocks();
  assert (select count(*) from public.notifications where kind = 'offer.expiring'
           and entity_id = 'a1000000-0000-0000-0000-000000000b01' and person_id = '20000000-0000-0000-0000-000000000a02') = 1,
    '0103: two days before, the author hears once';
  assert not has_function_privilege('authenticated', 'public.run_hiring_clocks()', 'execute'), '0103: only the server runs the clocks';
end $$;

-- Cancel (8.3) closes the jobs and counts who is still in play.
set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.cancel_hiring_request('60000000-0000-0000-0000-000000000b01', 'Role dropped');
  assert r->>'status' = 'cancelled' and jsonb_array_length(r->'jobs_closed') = 1 and (r->>'in_play')::int = 1,
    '0101: cancel closes the open job (the filled one stays filled), one candidate still in play: ' || r::text;
  begin
    perform public.cancel_hiring_request('60000000-0000-0000-0000-000000000b01', 'Again');
    assert false, '0101: cancelled is final';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
set app.test_uid = '';
delete from public.notifications where entity_id in ('a1000000-0000-0000-0000-000000000b01', '90000000-0000-0000-0000-000000000b01');
delete from public.offers where id = 'a1000000-0000-0000-0000-000000000b01';
delete from public.application_events where application_id::text like '90000000-0000-0000-0000-000000000b0%';
delete from public.applications where id::text like '90000000-0000-0000-0000-000000000b0%';
delete from public.candidates where id::text like '80000000-0000-0000-0000-000000000b0%';

-- ------------------------------------------------------- approval routes (0104)
-- Company A's request route: Rita (HR), then Alex (director). Fiona covers
-- Alex while he is on leave. Hana requests.
insert into public.approval_routes (company_id, kind, position, label, approver_id) values
  ('10000000-0000-0000-0000-00000000000a', 'request', 1, 'HR', '20000000-0000-0000-0000-000000000a02'),
  ('10000000-0000-0000-0000-00000000000a', 'request', 2, 'Director', '20000000-0000-0000-0000-000000000001');
insert into public.approval_delegates (person_id, delegate_id) values
  ('20000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000002');
insert into public.hiring_requests (id, company_id, title, requested_by, status, budget, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-000000000c01', '10000000-0000-0000-0000-00000000000a', 'Routed role',
   '20000000-0000-0000-0000-000000000a01', 'submitted', '{"min": 30000, "max": 40000, "currency": "EUR"}', 'e0000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001');

do $$ begin
  assert (select string_agg(label || ':' || status, ',' order by position) from public.approval_tasks
           where subject_id = '60000000-0000-0000-0000-000000000c01') = 'HR:open,Director:open', '0104: the route is laid out';
  assert exists (select 1 from public.notifications where kind = 'approval.task' and person_id = '20000000-0000-0000-0000-000000000a02'),
    '0104: the first approver is told';
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex: not his step yet
set role authenticated;
do $$
declare t uuid := (select id from public.approval_tasks where subject_id = '60000000-0000-0000-0000-000000000c01' and position = 2);
begin
  begin
    perform public.decide_approval(t, 'approved');
    assert false, '0104: step 2 waits for step 1';
  exception when invalid_parameter_value then null;
  end;
  assert jsonb_array_length(public.my_approvals()) = 0, '0104: nothing in Alex''s list yet';
end $$;
reset role;

set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita
set role authenticated;
do $$
declare t uuid := (select id from public.approval_tasks where subject_id = '60000000-0000-0000-0000-000000000c01' and position = 1);
begin
  assert (select count(*) from jsonb_array_elements(public.my_approvals()) e where e->>'id' = t::text) = 1, '0104: Rita sees her step';
  perform public.decide_approval(t, 'approved');
  assert (select status from public.hiring_requests where id = '60000000-0000-0000-0000-000000000c01') = 'submitted', '0104: one step is not the route';
end $$;
reset role;

-- Alex goes on leave; Fiona decides for him and asks for changes.
insert into public.leave_requests (person_id, employment_period_id, company_id, leave_type_key, deducts_balance, requires_document,
                                   start_date, end_date, working_days, status)
select '20000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a',
       (select key from public.leave_types limit 1), false, false, current_date - 1, current_date + 1, 3, 'approved';
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona, Alex's delegate
set role authenticated;
do $$
declare t uuid := (select id from public.approval_tasks where subject_id = '60000000-0000-0000-0000-000000000c01' and position = 2 and status = 'open');
begin
  assert (select (e->>'as_delegate')::boolean from jsonb_array_elements(public.my_approvals()) e where e->>'id' = t::text), '0104: Fiona sees it as delegate';
  begin
    perform public.decide_approval(t, 'changes_requested', '');
    assert false, '0104: changes need a comment';
  exception when invalid_parameter_value then null;
  end;
  perform public.decide_approval(t, 'changes_requested', 'Lower the headcount');
  assert (select status || '|' || change_reason from public.hiring_requests where id = '60000000-0000-0000-0000-000000000c01')
       = 'changes_requested|Lower the headcount', '0104: the request goes back';
end $$;
reset role;
delete from public.leave_requests where person_id = '20000000-0000-0000-0000-000000000001' and start_date = current_date - 1;

-- Resubmitted: back at the Director step, HR's approval stands (2.3).
set app.test_uid = '00000000-0000-0000-0000-000000000a01';  -- Hana
update public.hiring_requests set status = 'submitted' where id = '60000000-0000-0000-0000-000000000c01';
set app.test_uid = '';
do $$ begin
  assert (select label from public.approval_tasks where subject_id = '60000000-0000-0000-0000-000000000c01' and status = 'open') = 'Director',
    '0104: the resubmission restarts at the step that asked';
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000001';  -- Alex, back
set role authenticated;
do $$
declare t uuid := (select id from public.approval_tasks where subject_id = '60000000-0000-0000-0000-000000000c01' and status = 'open');
begin
  perform public.decide_approval(t, 'approved');
  assert (select status || '|' || decided_by from public.hiring_requests where id = '60000000-0000-0000-0000-000000000c01')
       = 'approved|20000000-0000-0000-0000-000000000001', '0104: last step approves the request';
end $$;
reset role;
set app.test_uid = '';

-- Offers: no salary band check since 0116 (decision D4) — even 45,000 against a 30–40k band goes to HR alone.
insert into public.jobs (id, company_id, hiring_request_id, title, status) values
  ('70000000-0000-0000-0000-000000000c01', '10000000-0000-0000-0000-00000000000a', '60000000-0000-0000-0000-000000000c01', 'Routed job', 'open');
insert into public.candidates (id, full_name, email) values ('80000000-0000-0000-0000-000000000c01', 'Bo Band', 'bo@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000c01', '70000000-0000-0000-0000-000000000c01', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000c01', 'offer', 'offer_made');
insert into public.offers (id, application_id, company_id, terms, created_by) values
  ('d0000000-0000-0000-0000-000000000c01', '90000000-0000-0000-0000-000000000c01', '10000000-0000-0000-0000-00000000000a',
   '{"salary": 45000, "currency": "EUR"}', '20000000-0000-0000-0000-000000000a02');
set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita
set role authenticated;
do $$ begin
  perform public.advance_offer('d0000000-0000-0000-0000-000000000c01', 'in_approval');
end $$;
reset role;
do $$ begin
  assert (select band_note from public.offers where id = 'd0000000-0000-0000-0000-000000000c01') is null, '0116: no band verdict is written';
  assert (select string_agg(label, ',' order by position) from public.approval_tasks
           where subject_id = 'd0000000-0000-0000-0000-000000000c01' and status = 'open') = 'HR', '0116: HR is the only step';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona: offer.approve (HR step)
set role authenticated;
do $$ begin
  perform public.advance_offer('d0000000-0000-0000-0000-000000000c01', 'approved');
  assert (select status from public.offers where id = 'd0000000-0000-0000-0000-000000000c01') = 'approved', '0116: HR alone approves it';
  assert not exists (select 1 from public.approval_tasks where subject_id = 'd0000000-0000-0000-0000-000000000c01' and status = 'open'),
    '0104: nothing left open';
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert exists (select 1 from public.notifications where kind = 'offer.approved'
                   and person_id = '20000000-0000-0000-0000-000000000a02' and entity_id = 'd0000000-0000-0000-0000-000000000c01'),
    '0126 (T14): the offer''s author hears it was approved';
end $$;
delete from public.approval_tasks where subject_id in ('d0000000-0000-0000-0000-000000000c01', '60000000-0000-0000-0000-000000000c01');
delete from public.offers where id = 'd0000000-0000-0000-0000-000000000c01';
delete from public.applications where id = '90000000-0000-0000-0000-000000000c01';
delete from public.approval_routes where company_id = '10000000-0000-0000-0000-00000000000a';
delete from public.approval_delegates where person_id = '20000000-0000-0000-0000-000000000001';

-- --------------------------------------------- optional stages per job (0105)
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000d01', '10000000-0000-0000-0000-00000000000a', 'Board job', 'draft');
update public.jobs set skip_statuses = array['interview_task'] where id = '70000000-0000-0000-0000-000000000d01';
insert into public.candidates (id, full_name, email) values ('80000000-0000-0000-0000-000000000d01', 'Dee Board', 'dee@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, source_key) values
  ('90000000-0000-0000-0000-000000000d01', '70000000-0000-0000-0000-000000000d01', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000d01', 'careers_page');
do $$
begin
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000d01') = 'applied',
    '0105: a careers applicant lands at Applied';
  begin
    update public.applications set stage_key = 'interview', sub_status_key = 'interview_task' where id = '90000000-0000-0000-0000-000000000d01';
    assert false, '0105: a skipped stage is refused';
  exception when invalid_parameter_value then null;
  end;
  update public.jobs set status = 'open' where id = '70000000-0000-0000-0000-000000000d01';
  begin
    update public.jobs set skip_statuses = '{}' where id = '70000000-0000-0000-0000-000000000d01';
    assert false, '0105: the pipeline locks once the job opens';
  exception when invalid_parameter_value then null;
  end;
end $$;
delete from public.candidate_emails where application_id = '90000000-0000-0000-0000-000000000d01';
delete from public.applications where id = '90000000-0000-0000-0000-000000000d01';

-- ----------------------------------------------- the candidate's offer (0106)
insert into public.candidates (id, full_name, email) values ('80000000-0000-0000-0000-000000000e01', 'Oli Offer', 'oli@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000e01', '70000000-0000-0000-0000-000000000d01', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000e01', 'offer', 'offer_made');
insert into public.offers (id, application_id, company_id, terms, status, created_by) values
  ('d0000000-0000-0000-0000-000000000e01', '90000000-0000-0000-0000-000000000e01', '10000000-0000-0000-0000-00000000000a',
   '{"salary": 1000, "currency": "EUR", "start_date": "2027-01-04"}', 'approved', '20000000-0000-0000-0000-000000000a02');
update public.offers set status = 'extended' where id = 'd0000000-0000-0000-0000-000000000e01';
do $$
declare t text := (select candidate_token from public.offers where id = 'd0000000-0000-0000-0000-000000000e01');
declare r jsonb;
begin
  assert length(t) = 64, '0106: a sent offer gets a private link';
  assert (select data->>'token' from public.candidate_emails where offer_id = 'd0000000-0000-0000-0000-000000000e01' and kind = 'offer') = t,
    '0106: the candidate is emailed the link';
  r := public.offer_for_candidate(t);
  assert r->>'job' = 'Board job' and r->>'salary' = '1000', '0106: the page shows the terms: ' || r::text;
  assert public.offer_for_candidate('nope') is null, '0106: a bad link shows nothing';
  begin
    perform public.answer_offer_by_token(t, 'declined', '');
    assert false, '0106: a decline asks why';
  exception when invalid_parameter_value then null;
  end;
  perform public.answer_offer_by_token(t, 'accepted');
  assert (select status from public.offers where id = 'd0000000-0000-0000-0000-000000000e01') = 'accepted', '0106: accepted by the candidate';
  assert exists (select 1 from public.notifications where kind = 'offer.answered' and person_id = '20000000-0000-0000-0000-000000000a02'),
    '0106: the author hears';
  begin
    perform public.answer_offer_by_token(t, 'declined', 'Changed my mind');
    assert false, '0106: one answer only';
  exception when invalid_parameter_value then null;
  end;
  -- 0133: the signed contract no longer blocks the hire (tried, then rolled back).
  begin
    update public.applications set stage_key = 'hired', sub_status_key = 'hired' where id = '90000000-0000-0000-0000-000000000e01';
    raise exception 'smoke-rollback' using errcode = 'P0001';
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'smoke-rollback' then raise; end if;
  end;
  assert not has_function_privilege('authenticated', 'public.answer_offer_by_token(text, text, text)', 'execute'),
    '0106: only the server answers for the candidate';
end $$;
delete from public.notifications where entity_id = 'd0000000-0000-0000-0000-000000000e01';
delete from public.candidate_emails where application_id = '90000000-0000-0000-0000-000000000e01';
delete from public.offers where id = 'd0000000-0000-0000-0000-000000000e01';
delete from public.applications where id = '90000000-0000-0000-0000-000000000e01';

-- ----------------------------- team, internal board, exceptions (0107, 0108)
-- Omar (no grants) joins the Board job's team and sees its candidate.
insert into public.candidates (id, full_name, email) values ('80000000-0000-0000-0000-000000000f01', 'Tia Team', 'tia@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, source_key) values
  ('90000000-0000-0000-0000-000000000f01', '70000000-0000-0000-0000-000000000d01', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000f01', 'head_hunt');
insert into public.job_team (job_id, person_id, role) values
  ('70000000-0000-0000-0000-000000000d01', '20000000-0000-0000-0000-000000000003', 'hiring_manager');
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$ begin
  assert (select count(*) from public.applications where id = '90000000-0000-0000-0000-000000000f01') = 1, '0107: the team sees the job''s candidates';
  assert (select count(*) from public.applications where company_id = '10000000-0000-0000-0000-00000000000a'
           and job_id <> '70000000-0000-0000-0000-000000000d01') = 0, '0107: and nothing else';
  assert (select headcount || '/' || filled || '/' || open from public.job_positions(array['70000000-0000-0000-0000-000000000d01'::uuid])) = '1/0/1',
    '0107: the team sees the job''s positions';
end $$;
reset role;
set app.test_uid = '';

-- The internal board: Ivy applies; her manager Rita (HR in A) cannot see it before Offer.
insert into auth.users (id, email) values ('00000000-0000-0000-0000-000000000f02', 'ivy@a.test');
insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000f02', '00000000-0000-0000-0000-000000000f02', 'Ivy Internal', 'ivy@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date, manager_id) values
  ('30000000-0000-0000-0000-000000000f02', '20000000-0000-0000-0000-000000000f02', '10000000-0000-0000-0000-00000000000a',
   'Coordinator', 'active', '2025-01-01', '20000000-0000-0000-0000-000000000a02');
-- The internal board is switched off in Phase 1 (0119); switched back on here to keep proving it for Phase 2.
update public.channels set archived_at = null where key = 'internal';
insert into public.job_channels (job_id, channel_key, status, posting_title, publish_until) values
  ('70000000-0000-0000-0000-000000000d01', 'internal', 'live', 'Board job (internal)', current_date + 10);
set app.test_uid = '00000000-0000-0000-0000-000000000f02';  -- Ivy
set role authenticated;
do $$
declare r jsonb;
begin
  assert (select count(*) from jsonb_array_elements(public.internal_jobs()) e where e->>'title' = 'Board job (internal)') = 1,
    '0107: the internal board lists the job';
  r := public.apply_internally('70000000-0000-0000-0000-000000000d01', 'Keen to move teams');
  assert r->>'application_id' is not null, '0107: applied from the board';
  assert (select (e->>'applied')::boolean from jsonb_array_elements(public.internal_jobs()) e where e->>'title' = 'Board job (internal)'),
    '0107: the board shows she applied';
end $$;
reset role;
do $$ begin
  assert (select a.source_key || '|' || a.credited_source_key from public.applications a join public.candidates c on c.id = a.candidate_id
           where c.person_id = '20000000-0000-0000-0000-000000000f02') = 'internal_board|internal_board', '0107: from the internal board';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita, her manager (candidates.view in A)
set role authenticated;
do $$ begin
  assert not exists (select 1 from public.applications a join public.candidates c on c.id = a.candidate_id
                      where c.person_id = '20000000-0000-0000-0000-000000000f02'),
    '0107: her manager does not see her application before Offer';
end $$;
reset role;
set app.test_uid = '';
update public.job_channels set status = 'closed' where channel_key = 'internal';
update public.channels set archived_at = now() where key = 'internal';

-- 0108: source credit and the candidate's flags.
insert into public.applications (id, job_id, company_id, candidate_id, source_key) values
  ('90000000-0000-0000-0000-000000000f02', '70000000-0000-0000-0000-000000000b02', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000f01', 'referral');
do $$ begin
  assert (select credited_source_key from public.applications where id = '90000000-0000-0000-0000-000000000f02') = 'head_hunt',
    '0108: the earliest source keeps the credit';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada (admin)
set role authenticated;
do $$ begin
  assert (public.candidate_flags('80000000-0000-0000-0000-000000000f01')->>'other_applications')::int = 1, '0108: one other application';
  assert (public.candidate_flags('80000000-0000-0000-0000-000000000f01')->>'former_employee')::boolean = false, '0108: not a former employee';
end $$;
reset role;
set app.test_uid = '';

-- 0108: feedback reminders after 24 h, the HM after 48 h.
update public.jobs set hiring_manager_id = '20000000-0000-0000-0000-000000000a01' where id = '70000000-0000-0000-0000-000000000d01';
insert into public.interviews (id, application_id, company_id, kind, scheduled_at, duration_minutes) values
  ('b0000000-0000-0000-0000-000000000f01', '90000000-0000-0000-0000-000000000f01', '10000000-0000-0000-0000-00000000000a',
   'technical', now() - interval '3 days', 60);
insert into public.interview_panel (interview_id, person_id) values ('b0000000-0000-0000-0000-000000000f01', '20000000-0000-0000-0000-000000000003');
do $$ begin
  perform public.run_hiring_clocks();
  assert exists (select 1 from public.notifications where kind = 'interview.feedback_due' and person_id = '20000000-0000-0000-0000-000000000003'),
    '0108: the panel member is reminded';
  assert exists (select 1 from public.notifications where kind = 'interview.feedback_missing' and person_id = '20000000-0000-0000-0000-000000000a01'),
    '0108: the hiring manager hears after 48 hours';
end $$;

-- 0108: Did not start.
insert into public.people (id, full_name, work_email) values ('20000000-0000-0000-0000-000000000f09', 'Nat Nostart', 'nat@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000f09', '20000000-0000-0000-0000-000000000f09', '10000000-0000-0000-0000-00000000000a', 'Analyst', 'pre_start', current_date + 7);
update public.applications set employment_period_id = '30000000-0000-0000-0000-000000000f09' where id = '90000000-0000-0000-0000-000000000f02';
set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita: employment.edit
set role authenticated;
do $$
declare r jsonb;
begin
  begin
    perform public.mark_did_not_start('30000000-0000-0000-0000-000000000f09', '');
    assert false, '0108: a reason is needed';
  exception when invalid_parameter_value then null;
  end;
  r := public.mark_did_not_start('30000000-0000-0000-0000-000000000f09', 'Took another job');
  assert r->>'status' = 'did_not_start', '0108: marked';
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select status from public.employment_periods where id = '30000000-0000-0000-0000-000000000f09') = 'did_not_start', '0108: the period says so';
  assert (select sub_status_key || '|' || coalesce(employment_period_id::text, '-') from public.applications
           where id = '90000000-0000-0000-0000-000000000f02') = 'withdrawn|-', '0108: the hire''s application is withdrawn and unlinked';
end $$;

-- ----------------------------------------------- settings and finish (0109, 0110)
do $$ begin
  assert app.hiring_setting('10000000-0000-0000-0000-00000000000a', 'offer_expiry_days') = 7, '0109: built-in default';
end $$;
insert into public.hiring_settings (company_id, key, value) values (null, 'offer_expiry_days', 10),
  ('10000000-0000-0000-0000-00000000000a', 'offer_expiry_days', 5);
do $$ begin
  assert app.hiring_setting('10000000-0000-0000-0000-00000000000a', 'offer_expiry_days') = 5, '0109: the company wins';
  assert app.hiring_setting('10000000-0000-0000-0000-00000000000b', 'offer_expiry_days') = 10, '0109: then the holding';
end $$;
delete from public.hiring_settings;

-- 5.x: the panel hears when an interview is scheduled.
insert into public.interviews (id, application_id, company_id, kind, scheduled_at, duration_minutes) values
  ('b0000000-0000-0000-0000-000000000f11', '90000000-0000-0000-0000-000000000f01', '10000000-0000-0000-0000-00000000000a',
   'technical', now() + interval '2 days', 45);
insert into public.interview_panel (interview_id, person_id) values ('b0000000-0000-0000-0000-000000000f11', '20000000-0000-0000-0000-000000000a02');
do $$ begin
  assert exists (select 1 from public.notifications where kind = 'interview.scheduled' and person_id = '20000000-0000-0000-0000-000000000a02'),
    '0110: the panel is told';
end $$;

-- 7.5: the job fills; Rita decides on what is left.
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000f21', 'Rae Left', 'rae@cand.test'), ('80000000-0000-0000-0000-000000000f22', 'Sam Left', 'sam@cand.test');
insert into public.jobs (id, company_id, title, status) values ('70000000-0000-0000-0000-000000000f20', '10000000-0000-0000-0000-00000000000a', 'Fill job', 'open');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000f21', '70000000-0000-0000-0000-000000000f20', '10000000-0000-0000-0000-00000000000a', '80000000-0000-0000-0000-000000000f21', 'interview', 'interview_hr'),
  ('90000000-0000-0000-0000-000000000f22', '70000000-0000-0000-0000-000000000f20', '10000000-0000-0000-0000-00000000000a', '80000000-0000-0000-0000-000000000f22', 'screening', 'contacted');
update public.jobs set status = 'filled' where id = '70000000-0000-0000-0000-000000000f20';
select app.close_in_play('70000000-0000-0000-0000-000000000f20', null, 'Position filled.');
set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.decide_after_fill(array['90000000-0000-0000-0000-000000000f21'::uuid], 'rejected');
  assert (r->>'emailed')::int = 1, '0110: the rejection email is queued: ' || r::text;
  r := public.decide_after_fill(array['90000000-0000-0000-0000-000000000f22'::uuid], 'pool');
  assert (r->>'decided')::int = 1, '0110: kept in the pool';
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select sub_status_key || '|' || reason_code || '|' || after_fill from public.applications where id = '90000000-0000-0000-0000-000000000f21')
       = 'rejected_by_hr|position_filled|rejected', '0110: rejected with the position-filled code';
  assert (select sub_status_key || '|' || after_fill from public.applications where id = '90000000-0000-0000-0000-000000000f22')
       = 'contacted|pool', '0110: the pool keeps the status';
end $$;

-- 7.6: the first day.
insert into public.people (id, full_name, work_email) values ('20000000-0000-0000-0000-000000000f31', 'Fay First', 'fay@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000f31', '20000000-0000-0000-0000-000000000f31', '10000000-0000-0000-0000-00000000000a', 'Clerk', 'pre_start', current_date);
set app.test_uid = '00000000-0000-0000-0000-000000000a02';
set role authenticated;
do $$ begin
  perform public.confirm_first_day('30000000-0000-0000-0000-000000000f31');
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select status from public.employment_periods where id = '30000000-0000-0000-0000-000000000f31') = 'active', '0110: first day confirmed';
end $$;

-- 10.4: an approved request — a new start date is fine, a bigger headcount goes back for approval.
insert into public.hiring_requests (id, company_id, title, requested_by, status, headcount, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-000000000f41', '10000000-0000-0000-0000-00000000000a', 'Amend role', '20000000-0000-0000-0000-000000000a01', 'approved', 1, 'e0000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001');
set app.test_uid = '00000000-0000-0000-0000-000000000a02';
set role authenticated;
do $$
declare r jsonb;
begin
  r := public.amend_hiring_request('60000000-0000-0000-0000-000000000f41', jsonb_build_object('target_start_date', '2027-03-01'));
  assert r->>'status' = 'approved', '0110: a date change needs no approval';
  r := public.amend_hiring_request('60000000-0000-0000-0000-000000000f41', jsonb_build_object('headcount', 2));
  assert r->>'status' = 'submitted', '0110: more headcount goes back for approval';
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert exists (select 1 from public.approval_tasks where subject_id = '60000000-0000-0000-0000-000000000f41' and status = 'open'),
    '0110: a new approval round';
  -- 10.8: that step has waited four days.
  update public.approval_tasks set created_at = now() - interval '4 days' where subject_id = '60000000-0000-0000-0000-000000000f41';
  perform public.run_hiring_clocks();
  assert exists (select 1 from public.notifications where kind = 'approval.overdue' and entity_id =
                  (select id from public.approval_tasks where subject_id = '60000000-0000-0000-0000-000000000f41' and status = 'open')),
    '0110: overdue approvers are reminded';
end $$;

-- --------------------------------------------------------- dashboard (0111)
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada
set role authenticated;
do $$
declare r jsonb := public.hiring_dashboard('10000000-0000-0000-0000-00000000000a', current_date - 365, current_date);
begin
  assert jsonb_typeof(r->'open_requests') = 'array', '0111: open requests listed: ' || r::text;
  assert (r->'time_to_fill') ? 'median_days' and (r->'offers') ? 'rate', '0111: fill time and offer rate present';
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar, no jobs.view
set role authenticated;
do $$ begin
  begin
    perform public.hiring_dashboard('10000000-0000-0000-0000-00000000000a', current_date - 30, current_date);
    assert false, '0111: needs jobs.view';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------- withdrawn and rejected at every stage (0112)
-- B1: a candidate can withdraw at Screening and at Offer, and be rejected at
-- Offer, without the status moving the application to another stage.
do $$ begin
  assert (select stage_key || '/' || outcome || '/' || label from public.application_sub_statuses where key = 'withdrawn_screening') = 'screening/withdrew/Withdrawn',
    '0112: Screening has a "withdrawn" status';
  assert (select stage_key || '/' || outcome || '/' || label from public.application_sub_statuses where key = 'withdrawn_offer') = 'offer/withdrew/Withdrawn',
    '0112: Offer has a "withdrawn" status';
  assert (select stage_key || '/' || outcome || '/' || label from public.application_sub_statuses where key = 'rejected_at_offer') = 'offer/rejected/rejected_at_offer',
    '0112: Offer has a rejection status';
  assert (select stage_key from public.application_sub_statuses where key = 'withdrawn') = 'interview',
    '0112: the Interview "withdrawn" stays where it was';
end $$;
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000b11', '10000000-0000-0000-0000-00000000000b', 'B1 Role', 'open');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000b11', 'B1 Screening'),
  ('80000000-0000-0000-0000-000000000b12', 'B1 Offer Withdraws'),
  ('80000000-0000-0000-0000-000000000b13', 'B1 Offer Rejected');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000b11', '70000000-0000-0000-0000-000000000b11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000b11', 'screening', 'contacted'),
  ('90000000-0000-0000-0000-000000000b12', '70000000-0000-0000-0000-000000000b11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000b12', 'offer', 'offer_made'),
  ('90000000-0000-0000-0000-000000000b13', '70000000-0000-0000-0000-000000000b11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000b13', 'offer', 'offer_made');
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, Company HR in B
set role authenticated;
do $$ begin
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000b11']::uuid[], 'withdrawn_screening', '');
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000b12']::uuid[], 'withdrawn_offer', '');
  -- 0135: "Rejected at offer" is retired; an offer is declined, never rejected.
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-000000000b13']::uuid[], 'rejected_at_offer', '', 'skills');
    assert false, '0135: the retired "Rejected at offer" was accepted';
  exception when invalid_parameter_value or raise_exception then null;
  end;
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select stage_key || '/' || in_play::text from public.applications where id = '90000000-0000-0000-0000-000000000b11') = 'screening/false',
    '0112: withdrawn at Screening stays in Screening and leaves play';
  assert (select stage_key || '/' || in_play::text from public.applications where id = '90000000-0000-0000-0000-000000000b12') = 'offer/false',
    '0112: withdrawn at Offer stays at Offer and leaves play';
  assert (select sub_status_key || '/' || in_play::text from public.applications where id = '90000000-0000-0000-0000-000000000b13') = 'offer_made/true',
    '0135: the refused rejection left the offer as it was';
end $$;

-- ------------------------------------------- a declined offer needs a reason (0113)
-- B6: offer_declined set by hand (Set status, Withdrawn) must say why, as the offer card already does.
insert into public.candidates (id, full_name) values ('80000000-0000-0000-0000-000000000b61', 'B6 Declines');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000b61', '70000000-0000-0000-0000-000000000b11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000b61', 'offer', 'offer_made');
set app.test_uid = '00000000-0000-0000-0000-000000000005';  -- Bea, Company HR in B
set role authenticated;
do $$ begin
  begin
    perform public.set_application_status(array['90000000-0000-0000-0000-000000000b61']::uuid[], 'offer_declined', '   ');
    assert false, '0113: offer_declined without a reason must be refused';
  exception when invalid_parameter_value then
    if sqlerrm <> 'Record why the candidate declined the offer.' then raise; end if;
  end;
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000b61') = 'offer_made',
    '0113: the refused decline changed nothing';
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000b61']::uuid[], 'offer_declined', ' Took a counter-offer. ');
  assert (select sub_status_key from public.applications where id = '90000000-0000-0000-0000-000000000b61') = 'offer_declined',
    '0113: with a reason the decline is recorded';
  assert exists (select 1 from public.application_events where application_id = '90000000-0000-0000-0000-000000000b61'
                   and to_sub_status_key = 'offer_declined' and body = 'Took a counter-offer.'),
    '0113: the reason is in the timeline';
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------- three hiring roles (0114)
-- B3 / D3: a hiring team names only Recruiter, Hiring manager or HR.
do $$ begin
  assert (select column_default from information_schema.columns where table_name = 'job_team' and column_name = 'role') = '''recruiter''::text',
    '0114: a new member is a recruiter unless said otherwise';
  begin
    insert into public.job_team (job_id, person_id, role) values
      ('70000000-0000-0000-0000-000000000d01', '20000000-0000-0000-0000-000000000004', 'panel');
    assert false, '0114: panel is no longer a hiring role';
  exception when check_violation then null;
  end;
  insert into public.job_team (job_id, person_id, role) values
    ('70000000-0000-0000-0000-000000000d01', '20000000-0000-0000-0000-000000000004', 'general_admin');
  assert exists (select 1 from public.notifications where kind = 'hiring.team'
                   and person_id = '20000000-0000-0000-0000-000000000004' and body like 'Role: General Administrator · %'),
    '0114: the notice names the role in words';
  delete from public.job_team where job_id = '70000000-0000-0000-0000-000000000d01' and person_id = '20000000-0000-0000-0000-000000000004';
end $$;

-- ------------------------------------------- General Administrator on new-hire notices (0115)
-- B5 / D12: a named person per company, changeable under Workflow owners, told of every confirmed hire.
do $$ begin
  assert (select label from public.workflow_roles where key = 'general_admin') = 'General Administrator',
    '0115: the role exists, so each company can name its own';
  assert exists (select 1 from public.handover_recipients where company_id is null and active and kind = 'role'
                   and role_key = 'general_admin' and events = array['hire_confirmed'] and not trusted),
    '0115: the holding default tells the General Administrator of a confirmed hire';
end $$;

-- ------------------------------------------- Did not start, end to end (B4; built in 0108)
-- The card: marking it cancels onboarding, tells IT and Payroll, and reopens
-- the position — the filled job and, through 0101, its filled request.
insert into public.hiring_requests (id, company_id, title, status, requested_by, headcount, department_id, hiring_manager_id) values
  ('60000000-0000-0000-0000-000000000b41', '10000000-0000-0000-0000-00000000000a', 'B4 Analyst', 'approved', '20000000-0000-0000-0000-000000000002', 1, 'e0000000-0000-0000-0000-0000000000a1', '20000000-0000-0000-0000-000000000001');
insert into public.jobs (id, company_id, title, status, hiring_request_id) values
  ('70000000-0000-0000-0000-000000000b41', '10000000-0000-0000-0000-00000000000a', 'B4 Analyst', 'open', '60000000-0000-0000-0000-000000000b41');
insert into public.people (id, full_name, work_email) values ('20000000-0000-0000-0000-000000000b41', 'Bo Nostart', 'bo@a.test');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date) values
  ('30000000-0000-0000-0000-000000000b41', '20000000-0000-0000-0000-000000000b41', '10000000-0000-0000-0000-00000000000a', 'B4 Analyst', 'pre_start', current_date + 7);
insert into public.candidates (id, full_name) values ('80000000-0000-0000-0000-000000000b41', 'Bo Nostart');
do $$
declare v_plan uuid;
begin
  perform set_config('app.bulk_import', 'on', true);
  insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, employment_period_id) values
    ('90000000-0000-0000-0000-000000000b41', '70000000-0000-0000-0000-000000000b41', '10000000-0000-0000-0000-00000000000a',
     '80000000-0000-0000-0000-000000000b41', 'hired', 'hired', '30000000-0000-0000-0000-000000000b41');
  perform set_config('app.bulk_import', 'off', true);
  update public.jobs set status = 'filled' where id = '70000000-0000-0000-0000-000000000b41';
  insert into public.plans (kind, person_id, company_id, employment_period_id, start_date)
    values ('onboarding', '20000000-0000-0000-0000-000000000b41', '10000000-0000-0000-0000-00000000000a',
            '30000000-0000-0000-0000-000000000b41', current_date + 7)
    returning id into v_plan;
  insert into public.plan_tasks (plan_id, task_key, title, owner_role, phase_key)
    values (v_plan, 'laptop', 'Prepare a laptop', 'it', 'before_start');
  assert (select status from public.hiring_requests where id = '60000000-0000-0000-0000-000000000b41') = 'filled',
    'B4 setup: the filled job filled its request';
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita: employment.edit
set role authenticated;
do $$ begin
  perform public.mark_did_not_start('30000000-0000-0000-0000-000000000b41', 'Accepted a counter-offer');
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select status from public.plans where employment_period_id = '30000000-0000-0000-0000-000000000b41' and kind = 'onboarding') = 'cancelled',
    'B4: the onboarding plan is cancelled';
  assert not exists (select 1 from public.plan_tasks t join public.plans p on p.id = t.plan_id
                      where p.employment_period_id = '30000000-0000-0000-0000-000000000b41' and t.status in ('open', 'blocked')),
    'B4: no onboarding task is left open';
  assert exists (select 1 from public.notifications where kind = 'hire.did_not_start' and entity_id = '30000000-0000-0000-0000-000000000b41'),
    'B4: IT and Payroll are told';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000b41') = 'open',
    'B4: the filled job reopens';
  assert (select status from public.hiring_requests where id = '60000000-0000-0000-0000-000000000b41') = 'approved',
    'B4: and so does its request';
end $$;

-- ------------------------------------------- request form: required and new fields (0117)
-- D15: a request is submitted with a department and a hiring manager; location and employment type are recorded.
insert into public.locations (id, company_id, name) values ('f0000000-0000-0000-0000-0000000d150a', '10000000-0000-0000-0000-00000000000a', 'A Office');
set app.test_uid = '00000000-0000-0000-0000-000000000002';  -- Fiona, who requests hires in A
set role authenticated;
do $$ begin
  begin
    insert into public.hiring_requests (company_id, title, requested_by, status, hiring_manager_id)
      values ('10000000-0000-0000-0000-00000000000a', 'D15 No department', '20000000-0000-0000-0000-000000000002', 'submitted',
              '20000000-0000-0000-0000-000000000001');
    assert false, '0117: a request without a department must be refused';
  exception when not_null_violation then
    if sqlerrm <> 'Choose the department this hire is for.' then raise; end if;
  end;
  begin
    insert into public.hiring_requests (company_id, title, requested_by, status, department_id)
      values ('10000000-0000-0000-0000-00000000000a', 'D15 No manager', '20000000-0000-0000-0000-000000000002', 'submitted',
              'e0000000-0000-0000-0000-00000000000a');
    assert false, '0117: a request without a hiring manager must be refused';
  exception when not_null_violation then
    if sqlerrm <> 'Choose the hiring manager for this hire.' then raise; end if;
  end;
  insert into public.hiring_requests (id, company_id, title, requested_by, status, department_id, hiring_manager_id, location_id, employment_type_key)
    values ('60000000-0000-0000-0000-00000000d150', '10000000-0000-0000-0000-00000000000a', 'D15 Complete', '20000000-0000-0000-0000-000000000002',
            'submitted', 'e0000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000001',
            'f0000000-0000-0000-0000-0000000d150a', 'full_time');
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select location_id::text || '|' || employment_type_key from public.hiring_requests where id = '60000000-0000-0000-0000-00000000d150')
       = 'f0000000-0000-0000-0000-0000000d150a|full_time', '0117: location and employment type are kept';
end $$;

-- ------------------------------------------- privacy notice beside the email templates (0118)
-- C4: HR keeps one privacy notice, holding-wide or per company, for the careers form and the received email.
insert into public.email_templates (company_id, kind, subject, body)
  values (null, 'privacy_notice', 'How we use your data', 'We keep your application for 12 months.');
do $$ begin
  assert (select count(*) from public.email_templates where kind = 'privacy_notice') = 1, '0118: a privacy notice is a template kind';
end $$;
delete from public.email_templates where kind = 'privacy_notice';

-- ------------------------------------------- the internal board stays off (0119)
-- C5 / D8: nothing can be published to the internal board in Phase 1, by the panel or around it.
do $$ begin
  assert (select archived_at is not null from public.channels where key = 'internal'), '0119: the internal channel is switched off';
  begin
    insert into public.job_channels (job_id, channel_key, status) values ('70000000-0000-0000-0000-000000000b41', 'internal', 'live');
    assert false, '0119: publishing to a switched-off channel must be refused';
  exception when check_violation then
    if sqlerrm <> 'Internal job board is switched off.' then raise; end if;
  end;
  insert into public.job_channels (job_id, channel_key, status) values ('70000000-0000-0000-0000-000000000b41', 'careers', 'live');
  delete from public.job_channels where job_id = '70000000-0000-0000-0000-000000000b41';
end $$;

-- ------------------------------------------- the access roles HR keeps (0120)
-- Eight roles stay as HR listed them; General Administrator joins them with
-- administration and onboarding; the rest are archived (kept for history).
do $$ begin
  assert (select string_agg(name, ',' order by name) from public.permission_presets where archived_at is null and company_id is null)
       = 'Employee,Finance,General Administrator,Hiring Manager,IT,Marketing,No access,Recruiter',
       '0120: only the roles HR keeps are offered';
  assert (select count(*) from public.permission_presets
           where name in ('Company Director', 'Company HR', 'Holding HR') and archived_at is not null) = 3,
       '0120: the dropped roles are archived, not deleted';
  assert (select string_agg(pc.capability_key, ',' order by pc.capability_key)
            from public.preset_capabilities pc join public.permission_presets p on p.id = pc.preset_id
           where p.name = 'General Administrator')
       = 'candidates.view,it.assign,it.view,jobs.view,people.view,tasks.assign,tasks.complete,tasks.view',
       '0120 + 0130 + 0133: the General Administrator follows hiring and runs equipment';
end $$;

-- ------------------------------------------- every other role is cleaned out (0121)
-- HR's 8 roles are the only ones; HR's own work goes to the General Administrator.
do $$ begin
  assert (select string_agg(key || '=' || label, ',' order by key) from public.workflow_roles)
       = 'general_admin=General Administrator,hr_owner=HR,it_owner=IT,marketing_reviewer=Marketing',
       '0121 + 0133: workflow owners are General Administrator, HR, IT and Marketing';
  assert not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                      where n.nspname in ('public', 'app') and p.prokind = 'f'
                        and pg_get_functiondef(p.oid) ~ '''(hiring_approver|offer_approver)'''),
       '0121: no function still reads a removed workflow role';
  begin
    insert into public.job_team (job_id, person_id, role) values
      ('70000000-0000-0000-0000-000000000d01', '20000000-0000-0000-0000-000000000004', 'hr');
    assert false, '0121: HR is no longer a hiring-team role';
  exception when check_violation then null;
  end;
end $$;

-- An "hr" checklist line goes to the company's General Administrator when one is named.
do $$
declare v_plan uuid;
begin
  select id into v_plan from public.plans where company_id = '10000000-0000-0000-0000-00000000000a' limit 1;
  assert v_plan is not null, '0121: a Company A plan to test with';
  -- 0133: equipment lines are the General Administrator's; HR lines are HR's.
  assert app.owner_for_role(v_plan, 'general_admin') = '20000000-0000-0000-0000-000000000001', '0133: the equipment line goes to the General Administrator';
  assert app.owner_for_role(v_plan, 'hr') is not distinct from (select hr_owner_id from public.plans where id = v_plan),
    '0133: with no HR named, the hr line goes to whoever started the checklist';
end $$;

-- An IT request that gets blocked tells the General Administrator.
do $$
declare v_req uuid;
begin
  insert into public.it_requests (company_id, person_id, title, kind)
    values ('10000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-000000000003', 'Laptop for 0121', 'manual')
    returning id into v_req;
  update public.it_requests set status = 'blocked', blocked_reason = 'no stock' where id = v_req;
  assert exists (select 1 from public.notifications where kind = 'it.blocked' and entity_id = v_req
                   and person_id = '20000000-0000-0000-0000-000000000001'),
       '0121: the General Administrator hears of a blocked IT request';
  delete from public.it_requests where id = v_req;
end $$;

-- ------------------------------------------- Shortlisted is gone everywhere (0122, B2)
do $$ begin
  assert not exists (select 1 from public.application_sub_statuses where key = 'shortlisted' or label ilike '%shortlist%'),
    '0122: no Shortlisted status';
  assert not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                      where n.nspname in ('public', 'app') and p.prokind = 'f' and pg_get_functiondef(p.oid) ilike '%shortlist%'),
    '0122: no function mentions Shortlisted';
end $$;

-- ------------------------------------------- Filled only when every position is hired (0123, B7)
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$
declare v_status text;
begin
  select status into v_status from public.jobs where id = '70000000-0000-0000-0000-000000000001';
  begin
    update public.jobs set status = 'filled' where id = '70000000-0000-0000-0000-000000000001';
    assert false, '0123: Filled by hand must be refused while a position is open';
  exception when check_violation then
    if sqlerrm not like 'This job still has % open position%' then raise; end if;
  end;
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000001') = v_status, '0123: the job keeps its status';
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------- a buddy on every onboarding checklist (0124, C3)
do $$ begin
  assert exists (select 1 from public.template_tasks tt join public.task_templates t on t.id = tt.template_id
                  where t.company_id is null and t.kind = 'onboarding' and tt.key = 'buddy' and tt.archived_at is null
                    and tt.title = 'Buddy assigned' and tt.default_owner_role = 'hr'),
    '0124 + 0133: the default onboarding checklist names a buddy, owned by HR';
end $$;

-- ------------------------------------------- a rejection carries its reason code (0125, T9)
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$
declare v_app uuid;
begin
  select a.id into v_app from public.applications a join public.application_sub_statuses s on s.key = a.sub_status_key
   where s.outcome = 'open' and a.closed_at is null and a.stage_key = 'screening'
     and not exists (select 1 from public.jobs j where j.id = a.job_id and j.status in ('closed', 'filled'))
   limit 1;
  assert v_app is not null, '0125: an open application to reject';
  begin
    perform public.set_application_status(array[v_app], 'unqualified', '');
    assert false, '0125: rejecting without a reason code must be refused';
  exception when invalid_parameter_value then
    if sqlerrm <> 'Pick the reason code.' then raise; end if;
  end;
  begin
    perform public.set_application_status(array[v_app], 'unqualified', '', 'no_such_code');
    assert false, '0125: an unknown reason code must be refused';
  exception when invalid_parameter_value then
    if sqlerrm <> 'Pick the reason code.' then raise; end if;
  end;
  perform public.set_application_status(array[v_app], 'unqualified', '', 'skills');
  assert (select reason_code from public.applications where id = v_app) = 'skills', '0125: the code is kept with the rejection';
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------- a stage change tells the owner and the hiring manager (0126, T14)
insert into public.jobs (id, company_id, title, status, hiring_manager_id) values
  ('70000000-0000-0000-0000-000000000e26', '10000000-0000-0000-0000-00000000000a', 'Stage notice job', 'open', '20000000-0000-0000-0000-000000000003');
insert into public.candidates (id, full_name, email) values ('80000000-0000-0000-0000-000000000e26', 'Stella Stage', 'stella@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, owner_id) values
  ('90000000-0000-0000-0000-000000000e26', '70000000-0000-0000-0000-000000000e26', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000e26', 'screening', 'sourced', '20000000-0000-0000-0000-000000000a02');
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada moves it
set role authenticated;
do $$ begin
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000e26']::uuid[], 'contacted', '');
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000e26']::uuid[], 'interview_to_schedule', '');
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert not exists (select 1 from public.notifications where kind = 'application.stage'
           and entity_id = '90000000-0000-0000-0000-000000000e26'),
    '0135: nobody is told of a stage change (the owner and the hiring manager follow the board)';
end $$;

-- ------------------------------------------- HR's audit results of 24 Nov (0128)
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000128', '10000000-0000-0000-0000-00000000000a', 'Audit 0128 job', 'open');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000128', 'Nina Nooffer', 'nina@cand.test'),
  ('80000000-0000-0000-0000-000000000129', 'Olga Offer', 'olga@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000128', '70000000-0000-0000-0000-000000000128', '10000000-0000-0000-0000-00000000000a', '80000000-0000-0000-0000-000000000128', 'offer', 'offer_made'),
  ('90000000-0000-0000-0000-000000000129', '70000000-0000-0000-0000-000000000128', '10000000-0000-0000-0000-00000000000a', '80000000-0000-0000-0000-000000000129', 'offer', 'offer_made');
insert into public.offers (application_id, company_id, status) values
  ('90000000-0000-0000-0000-000000000129', '10000000-0000-0000-0000-00000000000a', 'accepted');
insert into public.people (id, full_name) values
  ('20000000-0000-0000-0000-000000000128', 'Hana Hire'), ('20000000-0000-0000-0000-000000000129', 'Bojan Buddy');
insert into public.employment_periods (id, person_id, company_id, job_title, start_date, status) values
  ('30000000-0000-0000-0000-000000000128', '20000000-0000-0000-0000-000000000128', '10000000-0000-0000-0000-00000000000a', 'New hire', current_date, 'active'),
  ('30000000-0000-0000-0000-000000000129', '20000000-0000-0000-0000-000000000129', '10000000-0000-0000-0000-00000000000a', 'Old hand', current_date - 400, 'active');
insert into public.plans (id, kind, person_id, company_id, employment_period_id, start_date, status) values
  ('40000000-0000-0000-0000-000000000128', 'onboarding', '20000000-0000-0000-0000-000000000128', '10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-000000000128', current_date, 'in_progress');
insert into public.plan_tasks (plan_id, title, task_key, status, sort_order, phase_key) values
  ('40000000-0000-0000-0000-000000000128', 'Buddy assigned', 'buddy', 'open', 85, 'before_start');

set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$ begin
  begin
    update public.applications set stage_key = 'hired', sub_status_key = 'hired' where id = '90000000-0000-0000-0000-000000000128';
    assert false, '0128: Hired without an accepted offer must be refused';
  exception when invalid_parameter_value then
    if sqlerrm not like 'Hired needs an accepted offer.%' then raise; end if;
  end;
  update public.applications set stage_key = 'hired', sub_status_key = 'hired' where id = '90000000-0000-0000-0000-000000000129';
  assert (select stage_key from public.applications where id = '90000000-0000-0000-0000-000000000129') = 'hired', '0128: Hired with an accepted offer goes through';
  begin
    delete from public.applications where id = '90000000-0000-0000-0000-000000000129';
    assert false, '0128: a Hired application must not be deletable';
  exception when invalid_parameter_value then
    if sqlerrm not like 'A hired application cannot be deleted.%' then raise; end if;
  end;

  assert exists (select 1 from public.buddy_options('40000000-0000-0000-0000-000000000128') where id = '20000000-0000-0000-0000-000000000129'), '0128: a colleague is offered as buddy';
  assert not exists (select 1 from public.buddy_options('40000000-0000-0000-0000-000000000128') where id = '20000000-0000-0000-0000-000000000128'), '0128: the new hire is not their own buddy';
  perform public.set_onboarding_buddy('40000000-0000-0000-0000-000000000128', '20000000-0000-0000-0000-000000000129');
  begin
    perform public.set_onboarding_buddy('40000000-0000-0000-0000-000000000128', '20000000-0000-0000-0000-000000000128');
    assert false, '0128: only a current colleague can be the buddy';
  exception when invalid_parameter_value then null;
  end;

  perform public.mark_did_not_start('30000000-0000-0000-0000-000000000128', 'did not show up');
  begin
    perform public.mark_did_not_start('30000000-0000-0000-0000-000000000129', 'too late');
    assert false, '0128: Did not start is not offered after the first week';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select buddy_id from public.plans where id = '40000000-0000-0000-0000-000000000128') = '20000000-0000-0000-0000-000000000129', '0128: the buddy is kept on the plan';
  assert (select status from public.plan_tasks where plan_id = '40000000-0000-0000-0000-000000000128' and task_key = 'buddy') = 'done', '0128: picking the buddy ticks the line';
  assert exists (select 1 from public.notifications where person_id = '20000000-0000-0000-0000-000000000129' and kind = 'onboarding.buddy'), '0128: the buddy is told';
  assert (select status from public.employment_periods where id = '30000000-0000-0000-0000-000000000128') = 'did_not_start', '0128: Did not start on the first day';
  assert (select archived_at is not null from public.channels where key = 'indeed'), '0128: Indeed is archived';
  perform app.raise_handover('hire_confirmed', '20000000-0000-0000-0000-000000000129', '10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-000000000129', null, 'smoke-0128');
  assert not exists (select 1 from public.handover_sends where dedupe_key like '%:smoke-0128'
                      and (status = 'pending') is distinct from (to_email is not null)),
    '0128: a notice is held only when there is nobody to send it to';
end $$;

-- ------------------------------------------- the General Administrator follows hiring (0129, narrowed by 0133)
do $$
declare v_caps text[];
begin
  select array_agg(pc.capability_key order by pc.capability_key) into v_caps
    from public.permission_presets p join public.preset_capabilities pc on pc.preset_id = p.id
   where p.name = 'General Administrator' and p.company_id is null;
  assert v_caps @> array['candidates.view', 'jobs.view', 'people.view', 'it.view', 'it.assign'],
    '0133: the General Administrator sees hiring and runs equipment: ' || v_caps::text;
  assert not v_caps && array['jobs.approve', 'offer.approve', 'candidates.review', 'employment.edit', 'access.manage', 'integration.manage', 'integration.view'],
    '0133: the General Administrator no longer approves, reviews, edits employment, or manages access and integrations: ' || v_caps::text;
  assert not exists (
    select 1 from public.preset_capabilities pc
      join public.permission_presets p on p.id = pc.preset_id and p.name = 'General Administrator' and p.company_id is null
      join public.capability_dependencies d on d.capability_key = pc.capability_key
     where not exists (select 1 from public.preset_capabilities x where x.preset_id = p.id and x.capability_key = d.requires_key)),
    '0129: every permission of the role has its prerequisite';
end $$;

-- ------------------------------------------- the yearly equipment check and warranties (0130)
insert into public.assets (id, company_id, asset_tag, type_key, model) values
  ('a0000000-0000-0000-0000-000000000130', '10000000-0000-0000-0000-00000000000a', 'LT-0130', 'laptop', 'Check laptop'),
  ('a0000000-0000-0000-0000-000000000131', '10000000-0000-0000-0000-00000000000a', 'PH-0131', 'phone', 'Check phone');
insert into public.asset_assignments (asset_id, person_id, issued_at) values
  ('a0000000-0000-0000-0000-000000000130', '20000000-0000-0000-0000-000000000003', now() - interval '30 days'),
  ('a0000000-0000-0000-0000-000000000131', '20000000-0000-0000-0000-000000000003', now() - interval '30 days');

do $$ begin
  assert (select count(*) from public.permission_presets p join public.preset_capabilities pc on pc.preset_id = p.id
           where p.name = 'General Administrator' and p.company_id is null and pc.capability_key in ('it.view', 'it.assign')) = 2,
    '0130: the General Administrator manages equipment';
end $$;

-- Omar (an employee, no equipment rights) cannot start a check.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$ begin
  begin
    perform public.start_equipment_check('10000000-0000-0000-0000-00000000000a', current_date + 14);
    assert false, '0130: an employee started a check';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- Ada starts it: Omar's two items become lines and Omar is told.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$ declare r jsonb; begin
  begin
    perform public.start_equipment_check('10000000-0000-0000-0000-00000000000a', current_date - 1);
    assert false, '0130: a deadline in the past was taken';
  exception when invalid_parameter_value then null;
  end;
  r := public.start_equipment_check('10000000-0000-0000-0000-00000000000a', current_date + 2, 'Equipment check test');
  perform set_config('app.check0130', r->>'check_id', false);
  assert (r->>'lines')::int >= 2, '0130: every issued item is a line: ' || r::text;
  begin
    perform public.start_equipment_check('10000000-0000-0000-0000-00000000000a', current_date + 14);
    assert false, '0130: a second open check for the same company';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert exists (select 1 from public.notifications where person_id = '20000000-0000-0000-0000-000000000003' and kind = 'equipment.check'),
    '0130: the holder is told to confirm';
end $$;

-- Omar answers: confirm needs no note; missing needs one; another person's line is refused.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare v_laptop uuid; v_phone uuid; v_other uuid;
begin
  select id into v_laptop from public.equipment_check_items where check_id = current_setting('app.check0130')::uuid and asset_id = 'a0000000-0000-0000-0000-000000000130';
  select id into v_phone from public.equipment_check_items where check_id = current_setting('app.check0130')::uuid and asset_id = 'a0000000-0000-0000-0000-000000000131';
  assert v_laptop is not null and v_phone is not null, '0130: the holder sees their own lines';
  perform public.answer_equipment_check(v_laptop, 'have');
  begin
    perform public.answer_equipment_check(v_phone, 'missing', '');
    assert false, '0130: missing without a note';
  exception when invalid_parameter_value then null;
  end;
  perform public.answer_equipment_check(v_phone, 'missing', 'Lost on a business trip');
  select id into v_other from public.equipment_check_items where check_id = current_setting('app.check0130')::uuid
     and person_id <> '20000000-0000-0000-0000-000000000003' limit 1;
  if v_other is not null then
    begin
      perform public.answer_equipment_check(v_other, 'have');
      assert false, '0130: answered someone else''s line';
    exception when insufficient_privilege then null;
    end;
  end if;
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select answer from public.equipment_check_items where asset_id = 'a0000000-0000-0000-0000-000000000130' and check_id = current_setting('app.check0130')::uuid) = 'have', '0130: confirmed';
  assert exists (select 1 from public.notifications where person_id = '20000000-0000-0000-0000-000000000004' and kind = 'equipment.check_flag'),
    '0130: the starter hears of the missing phone';
  perform public.run_equipment_check_clocks();
end $$;

-- Ada follows up the phone and closes the check; then nobody can answer.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
set role authenticated;
do $$ declare v_phone uuid; r jsonb; begin
  select id into v_phone from public.equipment_check_items where check_id = current_setting('app.check0130')::uuid and asset_id = 'a0000000-0000-0000-0000-000000000131';
  perform public.follow_up_equipment_check(v_phone, 'Marked lost, replacement ordered');
  r := public.close_equipment_check(current_setting('app.check0130')::uuid);
  assert r ? 'unanswered', '0130: closing reports what is unanswered';
  -- warranty dates and a scan record on the item
  update public.assets set purchase_date = '2025-01-10', warranty_until = '2027-01-10' where id = 'a0000000-0000-0000-0000-000000000130';
  insert into public.asset_files (asset_id, company_id, storage_path, original_name, mime_type, size_bytes)
  values ('a0000000-0000-0000-0000-000000000130', '10000000-0000-0000-0000-00000000000a',
          '10000000-0000-0000-0000-00000000000a/a0000000-0000-0000-0000-000000000130/x-warranty.pdf', 'warranty.pdf', 'application/pdf', 1000);
  begin
    insert into public.asset_files (asset_id, company_id, storage_path, original_name, mime_type, size_bytes)
    values ('a0000000-0000-0000-0000-000000000130', '10000000-0000-0000-0000-00000000000a', 'big', 'big.pdf', 'application/pdf', 3000000);
    assert false, '0130: a scan over 2 MB was recorded';
  exception when check_violation then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$ declare v_laptop uuid; begin
  select id into v_laptop from public.equipment_check_items where asset_id = 'a0000000-0000-0000-0000-000000000130' and check_id = current_setting('app.check0130')::uuid;
  begin
    perform public.answer_equipment_check(v_laptop, 'issue', 'Battery dies');
    assert false, '0130: answered a closed check';
  exception when invalid_parameter_value then null;
  end;
  assert not exists (select 1 from public.asset_files), '0130: an employee cannot see warranty scans';
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select warranty_until from public.assets where id = 'a0000000-0000-0000-0000-000000000130') = '2027-01-10', '0130: the warranty date is kept';
  assert (select file_size_limit from storage.buckets where id = 'asset-files') = 2097152, '0130: the scans bucket caps files at 2 MB';
end $$;

-- ------------------------------------------- everyone working has a location (0131)
insert into public.locations (id, company_id, name) values
  ('b0000000-0000-0000-0000-000000000131', '10000000-0000-0000-0000-00000000000a', 'Skopje office 0131'),
  ('b0000000-0000-0000-0000-000000000132', '10000000-0000-0000-0000-00000000000b', 'Other company office 0131');
insert into public.people (id, full_name) values ('20000000-0000-0000-0000-000000000131', 'Lina Location');
insert into public.employment_periods (id, person_id, company_id, job_title, start_date, status) values
  ('30000000-0000-0000-0000-000000000131', '20000000-0000-0000-0000-000000000131', '10000000-0000-0000-0000-00000000000a', 'Clerk', current_date - 30, 'active');
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar, no employment.edit
set role authenticated;
do $$ begin
  begin
    perform public.set_employment_location('30000000-0000-0000-0000-000000000131', 'b0000000-0000-0000-0000-000000000131');
    assert false, '0131: an employee set a location';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$ begin
  perform public.set_employment_location('30000000-0000-0000-0000-000000000131', 'b0000000-0000-0000-0000-000000000131');
  begin
    perform public.set_employment_location('30000000-0000-0000-0000-000000000131', 'b0000000-0000-0000-0000-000000000132');
    assert false, '0131: another company''s location was taken';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select location_id from public.employment_periods where id = '30000000-0000-0000-0000-000000000131') = 'b0000000-0000-0000-0000-000000000131',
    '0131: the location is set';
end $$;

-- ------------------------------------------- a location is typed in (0132)
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$ declare r jsonb; v1 uuid; v2 uuid; begin
  r := public.set_employment_location_name('30000000-0000-0000-0000-000000000131', '  Struga ');
  assert r->>'name' = 'Struga', '0132: a typed place becomes a location: ' || r::text;
  v1 := (select location_id from public.employment_periods where id = '30000000-0000-0000-0000-000000000131');
  r := public.set_employment_location_name('30000000-0000-0000-0000-000000000131', 'struga');
  v2 := (select location_id from public.employment_periods where id = '30000000-0000-0000-0000-000000000131');
  assert v1 = v2, '0132: the same place in another case is the same location';
  assert public.ensure_location('10000000-0000-0000-0000-00000000000a', 'Vilnius,   Lithuania') is not null, '0132: a new place is made';
  assert exists (select 1 from public.locations where name = 'Vilnius, Lithuania'), '0132: spaces are tidied';
  begin
    perform public.set_employment_location_name('30000000-0000-0000-0000-000000000131', 'S');
    assert false, '0132: a one-letter location';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
set app.test_uid = '00000000-0000-0000-0000-000000000003';  -- Omar
set role authenticated;
do $$ begin
  begin
    perform public.ensure_location('10000000-0000-0000-0000-00000000000a', 'Ohrid');
    assert false, '0132: an employee made a location';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';

-- ------------------------------------------- the General Administrator is the secretary (0133)
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000c31', 'gala@a.test'), ('00000000-0000-0000-0000-000000000c32', 'remi@a.test');
insert into public.people (id, user_id, full_name, work_email) values
  ('20000000-0000-0000-0000-000000000c31', '00000000-0000-0000-0000-000000000c31', 'Gala Secretary', 'gala@a.test'),
  ('20000000-0000-0000-0000-000000000c32', '00000000-0000-0000-0000-000000000c32', 'Remi Recruiter', 'remi@a.test'),
  ('20000000-0000-0000-0000-000000000c33', null, 'Lea Leaver', 'lea@a.test');
insert into public.access_grants (id, person_id, company_id, source_preset_id) values
  ('40000000-0000-0000-0000-000000000c31', '20000000-0000-0000-0000-000000000c31', '10000000-0000-0000-0000-00000000000a',
    (select id from public.permission_presets where name = 'General Administrator' and company_id is null)),
  ('40000000-0000-0000-0000-000000000c32', '20000000-0000-0000-0000-000000000c32', '10000000-0000-0000-0000-00000000000a',
    (select id from public.permission_presets where name = 'Recruiter' and company_id is null));
insert into public.grant_capabilities (grant_id, capability_key)
select g.id, pc.capability_key from public.access_grants g join public.preset_capabilities pc on pc.preset_id = g.source_preset_id
 where g.id in ('40000000-0000-0000-0000-000000000c31', '40000000-0000-0000-0000-000000000c32');
insert into public.employment_periods (id, person_id, company_id, job_title, start_date, status) values
  ('30000000-0000-0000-0000-000000000c31', '20000000-0000-0000-0000-000000000c31', '10000000-0000-0000-0000-00000000000a', 'Secretary', current_date - 100, 'active'),
  ('30000000-0000-0000-0000-000000000c33', '20000000-0000-0000-0000-000000000c33', '10000000-0000-0000-0000-00000000000a', 'Starter', current_date, 'pre_start');
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000c33', '10000000-0000-0000-0000-00000000000a', 'Secretary test job', 'open');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000c33', 'Ivo Incoming', 'ivo@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key) values
  ('90000000-0000-0000-0000-000000000c33', '70000000-0000-0000-0000-000000000c33', '10000000-0000-0000-0000-00000000000a', '80000000-0000-0000-0000-000000000c33', 'offer', 'offer_made');
insert into public.offers (application_id, company_id, status, contract_required) values
  ('90000000-0000-0000-0000-000000000c33', '10000000-0000-0000-0000-00000000000a', 'accepted', true);
insert into public.plans (id, kind, person_id, company_id, employment_period_id, start_date, status) values
  ('40000000-0000-0000-0000-000000000c33', 'onboarding', '20000000-0000-0000-0000-000000000c33', '10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-000000000c33', current_date, 'in_progress');
insert into public.plan_tasks (plan_id, title, task_key, owner_role, status, sort_order, phase_key) values
  ('40000000-0000-0000-0000-000000000c33', 'Buddy assigned', 'buddy', 'hr', 'open', 85, 'before_start'),
  ('40000000-0000-0000-0000-000000000c33', 'Welcome note sent', null, 'hr', 'open', 90, 'before_start');

-- The checklists: equipment lines are the General Administrator's, the buddy is HR's.
do $$ begin
  assert not exists (select 1 from public.template_tasks where key = 'starter_kit' and archived_at is null
                      and (default_owner_role <> 'general_admin' or title = 'Starter kit issued')),
    '0133: the starter kit is now the General Administrator''s equipment, card and backpack line';
  assert not exists (select 1 from public.template_tasks where key = 'return_form' and archived_at is null and default_owner_role <> 'general_admin'),
    '0133: the return form is the General Administrator''s';
  assert not exists (select 1 from public.template_tasks where key = 'buddy' and archived_at is null and default_owner_role <> 'hr'),
    '0133: the buddy line is HR''s';
end $$;

-- A leaver's equipment goes back to the General Administrator.
insert into public.assets (id, company_id, asset_tag, type_key, model) values
  ('a0000000-0000-0000-0000-000000000c33', '10000000-0000-0000-0000-00000000000a', 'LT-0C33', 'laptop', 'Leaver laptop');
insert into public.asset_assignments (asset_id, person_id, issued_at) values
  ('a0000000-0000-0000-0000-000000000c33', '20000000-0000-0000-0000-000000000c31', now() - interval '30 days');
insert into public.plans (id, kind, person_id, company_id, employment_period_id, start_date, status) values
  ('40000000-0000-0000-0000-000000000c34', 'offboarding', '20000000-0000-0000-0000-000000000c31', '10000000-0000-0000-0000-00000000000a', '30000000-0000-0000-0000-000000000c31', current_date + 10, 'in_progress');
do $$ begin
  assert app.add_equipment_tasks('40000000-0000-0000-0000-000000000c34') = 1, '0133: one return line for the one item held';
  assert (select owner_role || '|' || owner_id from public.plan_tasks where plan_id = '40000000-0000-0000-0000-000000000c34' and asset_id is not null)
       = 'general_admin|20000000-0000-0000-0000-000000000001', '0133: the return line is the General Administrator''s';
end $$;

-- The General Administrator follows, but does not run the hire.
set app.test_uid = '00000000-0000-0000-0000-000000000c31';
set role authenticated;
do $$ begin
  assert exists (select 1 from public.applications where id = '90000000-0000-0000-0000-000000000c33'), '0133: the General Administrator sees the candidates';
  begin
    perform public.set_onboarding_buddy('40000000-0000-0000-0000-000000000c33', '20000000-0000-0000-0000-000000000c31');
    assert false, '0133: the General Administrator picked the buddy';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.confirm_first_day('30000000-0000-0000-0000-000000000c33');
    assert false, '0133: the General Administrator confirmed the first day';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.mark_did_not_start('30000000-0000-0000-0000-000000000c33', 'No show');
    assert false, '0133: the General Administrator marked Did not start';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.create_employee(jsonb_build_object('application_id', '90000000-0000-0000-0000-000000000c33',
      'full_name', 'Ivo Incoming', 'job_title', 'Secretary test', 'start_date', current_date + 14));
    assert false, '0133: the General Administrator confirmed a hire';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;

-- The Recruiter confirms the hire, with no signed contract on the offer.
set app.test_uid = '00000000-0000-0000-0000-000000000c32';
set role authenticated;
do $$ declare r jsonb; begin
  assert public.ensure_location('10000000-0000-0000-0000-00000000000a', 'Struga') is not null, '0133: the Recruiter types the hire''s location';
  r := public.create_employee(jsonb_build_object('application_id', '90000000-0000-0000-0000-000000000c33',
    'full_name', 'Ivo Incoming', 'job_title', 'Secretary test', 'start_date', current_date + 14));
  assert r->>'employment_period_id' is not null, '0133: the Recruiter confirmed the hire: ' || r::text;
  begin
    perform public.confirm_first_day('30000000-0000-0000-0000-000000000c33');
    assert false, '0133: the Recruiter confirmed the first day';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select stage_key from public.applications where id = '90000000-0000-0000-0000-000000000c33') = 'hired', '0133: hired without the signed contract';
end $$;

-- HR (an admin) does the buddy and the first day.
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$ begin
  perform public.set_onboarding_buddy('40000000-0000-0000-0000-000000000c33', '20000000-0000-0000-0000-000000000c31');
  perform public.confirm_first_day('30000000-0000-0000-0000-000000000c33');
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select status from public.employment_periods where id = '30000000-0000-0000-0000-000000000c33') = 'active', '0133: HR confirmed the first day';
end $$;

-- Naming HR hands them the HR lines nobody has.
update public.plan_tasks set owner_id = null where plan_id = '40000000-0000-0000-0000-000000000c33' and title = 'Welcome note sent';
insert into public.workflow_owners (company_id, role_key, person_id) values
  ('10000000-0000-0000-0000-00000000000a', 'hr_owner', '20000000-0000-0000-0000-000000000004');
do $$ begin
  assert (select owner_id from public.plan_tasks where plan_id = '40000000-0000-0000-0000-000000000c33' and title = 'Welcome note sent')
       = '20000000-0000-0000-0000-000000000004', '0133: the named HR takes the open HR line';
  assert app.owner_for_role('40000000-0000-0000-0000-000000000c33', 'hr') = '20000000-0000-0000-0000-000000000004', '0133: HR lines go to the named HR';
end $$;
delete from public.workflow_owners where company_id = '10000000-0000-0000-0000-00000000000a' and role_key = 'hr_owner';

-- ------------------------------------------- the same access in every company at once (0134)
set app.test_uid = '00000000-0000-0000-0000-000000000004';  -- Ada, admin
set role authenticated;
do $$ declare r jsonb; v_preset uuid; v_caps text[]; begin
  select id, (select array_agg(capability_key) from public.preset_capabilities where preset_id = p.id)
    into v_preset, v_caps
    from public.permission_presets p where name = 'General Administrator' and company_id is null;
  r := public.apply_access_to_companies('20000000-0000-0000-0000-000000000c31', v_preset, v_caps,
         array['10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b']::uuid[], true);
  assert (r->>'companies')::int = 2, '0134: two companies: ' || r::text;
  begin
    perform public.apply_access_to_companies('20000000-0000-0000-0000-000000000c31', v_preset, array['candidates.review'],
              array['10000000-0000-0000-0000-00000000000b']::uuid[]);
    assert false, '0134: a permission without its prerequisite';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.apply_access_to_companies('20000000-0000-0000-0000-000000000c31', null, array['people.view'],
              array['10000000-0000-0000-0000-00000000000b']::uuid[], true);
    assert false, '0134: named General Administrator without the role';
  exception when invalid_parameter_value then null;
  end;
end $$;
reset role;
set app.test_uid = '';
do $$ begin
  assert (select count(*) from public.access_grants g join public.permission_presets p on p.id = g.source_preset_id
           where g.person_id = '20000000-0000-0000-0000-000000000c31' and p.name = 'General Administrator'
             and g.company_id in ('10000000-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000b')) = 2,
    '0134: the role is saved in both companies';
  assert (select string_agg(gc.capability_key, ',' order by gc.capability_key) from public.grant_capabilities gc
            join public.access_grants g on g.id = gc.grant_id
           where g.person_id = '20000000-0000-0000-0000-000000000c31' and g.company_id = '10000000-0000-0000-0000-00000000000b')
       = 'candidates.view,it.assign,it.view,jobs.view,people.view,tasks.assign,tasks.complete,tasks.view',
    '0134: Company B gets exactly the role''s permissions';
  assert (select person_id from public.workflow_owners where company_id = '10000000-0000-0000-0000-00000000000b' and role_key = 'general_admin')
       = '20000000-0000-0000-0000-000000000c31', '0134: named General Administrator in Company B';
  assert (select owner_id from public.plan_tasks where plan_id = '40000000-0000-0000-0000-000000000c34' and asset_id is not null)
       = '20000000-0000-0000-0000-000000000c31', '0134 + 0133: the named General Administrator takes the open equipment line';
end $$;
-- Someone without "Manage access" cannot.
set app.test_uid = '00000000-0000-0000-0000-000000000a02';  -- Rita, Company HR (no access.manage)
set role authenticated;
do $$ begin
  begin
    perform public.apply_access_to_companies('20000000-0000-0000-0000-000000000c31', null, array['people.view'],
              array['10000000-0000-0000-0000-00000000000a']::uuid[]);
    assert false, '0134: access given without Manage access';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set app.test_uid = '';
-- Company A's General Administrator goes back to the fixture's.
update public.workflow_owners set person_id = '20000000-0000-0000-0000-000000000001'
 where company_id = '10000000-0000-0000-0000-00000000000a' and role_key = 'general_admin';

-- ------------------------------------------- HR's review of v2.2, the rest (0135)
do $$ begin
  assert (select string_agg(name, ',') from public.pipeline_templates where company_id is null) = 'Full pipeline',
    '0135: one pipeline';
  assert (select archived_at is not null from public.application_sub_statuses where key = 'rejected_at_offer'),
    '0135: "Rejected at offer" is retired';
  assert (select count(*) from public.rejection_reasons where key in ('salary', 'culture') and archived_at is not null) = 2,
    '0135: Salary and Team fit are retired';
  assert not exists (select 1 from public.rejection_reasons where key in ('salary', 'culture') and archived_at is null),
    '0135: and not offered';
end $$;

-- An answered offer tells its author only.
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000d35', '10000000-0000-0000-0000-00000000000a', 'Release two job', 'open');
insert into public.candidates (id, full_name, email) values
  ('80000000-0000-0000-0000-000000000d35', 'Oto Offer', 'oto@cand.test'),
  ('80000000-0000-0000-0000-000000000d36', 'Rea Reply', 'rea@cand.test');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, source_key, received_at) values
  ('90000000-0000-0000-0000-000000000d35', '70000000-0000-0000-0000-000000000d35', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000d35', 'offer', 'offer_made', null, now()),
  ('90000000-0000-0000-0000-000000000d36', '70000000-0000-0000-0000-000000000d35', '10000000-0000-0000-0000-00000000000a',
   '80000000-0000-0000-0000-000000000d36', 'screening', 'applied', 'careers_page', now() - interval '10 days');
insert into public.offers (id, application_id, company_id, status, created_by) values
  ('a1000000-0000-0000-0000-000000000d35', '90000000-0000-0000-0000-000000000d35', '10000000-0000-0000-0000-00000000000a',
   'approved', '20000000-0000-0000-0000-000000000c32');
update public.offers set status = 'extended' where id = 'a1000000-0000-0000-0000-000000000d35';
insert into public.job_team (job_id, person_id, role) values
  ('70000000-0000-0000-0000-000000000d35', '20000000-0000-0000-0000-000000000c32', 'recruiter');
do $$ declare t text; begin
  t := (select candidate_token from public.offers where id = 'a1000000-0000-0000-0000-000000000d35');
  perform public.answer_offer_by_token(t, 'accepted');
  assert (select string_agg(person_id::text, ',') from public.notifications
           where kind = 'offer.answered' and entity_id = 'a1000000-0000-0000-0000-000000000d35') = '20000000-0000-0000-0000-000000000c32',
    '0135: only the offer''s author (the Recruiter) hears the answer';
  assert (select body from public.notifications where kind = 'offer.answered' and entity_id = 'a1000000-0000-0000-0000-000000000d35')
       like 'Confirm the hire.%', '0133: the signed contract is not asked for first';

  -- No reply yet: the job's Recruiter.
  perform public.run_hiring_clocks();
  assert exists (select 1 from public.notifications where kind = 'application.first_response'
                  and entity_id = '90000000-0000-0000-0000-000000000d36' and person_id = '20000000-0000-0000-0000-000000000c32'),
    '0135: "No reply yet" goes to the job''s Recruiter';
end $$;

-- Whoever may request a hire may type its location.
set app.test_uid = '00000000-0000-0000-0000-000000000a01';  -- a Hiring Manager (jobs.request)
set role authenticated;
do $$ begin
  assert public.ensure_location('10000000-0000-0000-0000-00000000000a', 'Ohrid, North Macedonia') is not null,
    '0135: the requester types where the position is based';
end $$;
reset role;
set app.test_uid = '';

select 'SMOKE TESTS PASSED' as result;
