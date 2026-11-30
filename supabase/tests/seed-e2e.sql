-- seed-e2e.sql — data for Playwright against the LOCAL Supabase stack only.
--
-- Run by scripts/e2e-local.sh after scripts/e2e-local-seed.mjs has created
-- the three auth users (the people below link to them by email). Every row is
-- made up; nothing here comes from production. Fixed ids and ON CONFLICT DO
-- NOTHING keep it safe to run again on a stack kept with KEEP_STACK=1.
--
--   * a holding and one company under it (Snowball, short code SNOW: the code
--     the existing specs look up), with one department and one location;
--   * E2E Admin: platform admin, the company's director, HR contact and
--     General Administrator (TEST_USER_* in .env.e2e-local);
--   * E2E Hiring Manager: a grant made from the "Hiring Manager" role;
--   * E2E Recruiter: a grant made from the "Recruiter" role;
--   * E2E Hiring Approver: a hand-made grant with jobs.approve (no system role
--     carries it), so a step the requester may not decide has someone to
--     decide it (e.g. a job going back to Draft, 0138).
-- Hiring settings, pipeline templates, rejection reasons and the onboarding
-- template are holding-wide defaults the migrations already insert.

\set ON_ERROR_STOP on

begin;

do $$
declare
  v_missing text;
begin
  select string_agg(e, ', ') into v_missing
    from unnest(array['e2e-admin@peopleos.test', 'e2e-hiring-manager@peopleos.test',
                      'e2e-recruiter@peopleos.test', 'e2e-approver@peopleos.test']) e
   where not exists (select 1 from auth.users u where u.email = e);
  if v_missing is not null then
    raise exception 'Auth users missing (run scripts/e2e-local-seed.mjs first): %', v_missing;
  end if;
end $$;

-- ------------------------------------------------------------ companies
insert into public.companies (id, kind, name, short_code, country, country_code)
values ('00000000-0000-4000-8000-000000000001', 'holding', 'E2E Holding', 'E2EH', 'North Macedonia', 'MK')
on conflict (id) do nothing;

insert into public.companies (id, parent_company_id, kind, name, short_code, legal_name, city, country, country_code)
values ('00000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-000000000001', 'company',
        'Snowball', 'SNOW', 'Snowball DOOEL (E2E)', 'Skopje', 'North Macedonia', 'MK')
on conflict (id) do nothing;

insert into public.departments (id, company_id, name)
values ('00000000-0000-4000-8000-000000000011', '00000000-0000-4000-8000-000000000002', 'Engineering')
on conflict (id) do nothing;

insert into public.locations (id, company_id, name, country_code)
values ('00000000-0000-4000-8000-000000000021', '00000000-0000-4000-8000-000000000002', 'Skopje office', 'MK')
on conflict (id) do nothing;

-- --------------------------------------------------------------- people
insert into public.people (id, user_id, full_name, work_email)
select v.id, u.id, v.full_name, v.email
  from (values
    ('00000000-0000-4000-8000-000000000101'::uuid, 'E2E Admin', 'e2e-admin@peopleos.test'),
    ('00000000-0000-4000-8000-000000000102'::uuid, 'E2E Hiring Manager', 'e2e-hiring-manager@peopleos.test'),
    ('00000000-0000-4000-8000-000000000103'::uuid, 'E2E Recruiter', 'e2e-recruiter@peopleos.test'),
    ('00000000-0000-4000-8000-000000000104'::uuid, 'E2E Hiring Approver', 'e2e-approver@peopleos.test')
  ) as v(id, full_name, email)
  join auth.users u on u.email = v.email
on conflict (id) do nothing;

insert into public.employment_periods
  (id, person_id, company_id, job_title, department_id, location_id, employment_type_key, status, start_date)
values
  ('00000000-0000-4000-8000-000000000201', '00000000-0000-4000-8000-000000000101',
   '00000000-0000-4000-8000-000000000002', 'General Administrator',
   '00000000-0000-4000-8000-000000000011', '00000000-0000-4000-8000-000000000021', 'full_time', 'active', date '2025-01-06'),
  ('00000000-0000-4000-8000-000000000202', '00000000-0000-4000-8000-000000000102',
   '00000000-0000-4000-8000-000000000002', 'Engineering Lead',
   '00000000-0000-4000-8000-000000000011', '00000000-0000-4000-8000-000000000021', 'full_time', 'active', date '2025-01-06'),
  ('00000000-0000-4000-8000-000000000203', '00000000-0000-4000-8000-000000000103',
   '00000000-0000-4000-8000-000000000002', 'Recruiter',
   '00000000-0000-4000-8000-000000000011', '00000000-0000-4000-8000-000000000021', 'full_time', 'active', date '2025-01-06'),
  ('00000000-0000-4000-8000-000000000204', '00000000-0000-4000-8000-000000000104',
   '00000000-0000-4000-8000-000000000002', 'Operations Director',
   '00000000-0000-4000-8000-000000000011', '00000000-0000-4000-8000-000000000021', 'full_time', 'active', date '2025-01-06')
on conflict (id) do nothing;

-- ------------------------------------------------------------- the admin
insert into public.platform_admins (person_id)
values ('00000000-0000-4000-8000-000000000101')
on conflict (person_id) do nothing;

update public.companies
   set director_person_id = '00000000-0000-4000-8000-000000000101',
       hr_contact_person_id = '00000000-0000-4000-8000-000000000101'
 where id = '00000000-0000-4000-8000-000000000002'
   and director_person_id is null;

insert into public.workflow_owners (company_id, role_key, person_id)
values ('00000000-0000-4000-8000-000000000002', 'general_admin', '00000000-0000-4000-8000-000000000101')
on conflict (company_id, role_key) do nothing;

-- ------------------------------------- grants from the system roles (presets)
-- What the access editor writes: the grant names its role, and the role's
-- permissions are copied onto the grant.
insert into public.access_grants (id, person_id, company_id, source_preset_id, note)
select v.grant_id, v.person_id, '00000000-0000-4000-8000-000000000002', p.id, 'E2E seed'
  from (values
    ('00000000-0000-4000-8000-000000000302'::uuid, '00000000-0000-4000-8000-000000000102'::uuid, 'Hiring Manager'),
    ('00000000-0000-4000-8000-000000000303'::uuid, '00000000-0000-4000-8000-000000000103'::uuid, 'Recruiter')
  ) as v(grant_id, person_id, preset)
  join public.permission_presets p
    on p.name = v.preset and p.company_id is null and p.archived_at is null
on conflict (person_id, company_id) do nothing;

insert into public.grant_capabilities (grant_id, capability_key)
select g.id, pc.capability_key
  from public.access_grants g
  join public.preset_capabilities pc on pc.preset_id = g.source_preset_id
 where g.id in ('00000000-0000-4000-8000-000000000302', '00000000-0000-4000-8000-000000000303')
on conflict do nothing;

-- The approver's grant is made by hand: no system role carries jobs.approve.
insert into public.access_grants (id, person_id, company_id, note)
values ('00000000-0000-4000-8000-000000000304', '00000000-0000-4000-8000-000000000104',
        '00000000-0000-4000-8000-000000000002', 'E2E seed: hiring approver')
on conflict (person_id, company_id) do nothing;

insert into public.grant_capabilities (grant_id, capability_key)
select '00000000-0000-4000-8000-000000000304', c
  from unnest(array['jobs.view', 'jobs.approve', 'people.view']) c
on conflict do nothing;

-- Both grants must exist with permissions, or the roles were renamed.
do $$
begin
  if (select count(distinct g.id)
        from public.access_grants g
        join public.grant_capabilities c on c.grant_id = g.id
       where g.id in ('00000000-0000-4000-8000-000000000302', '00000000-0000-4000-8000-000000000303')) <> 2 then
    raise exception 'Hiring Manager / Recruiter grants were not made: is either system role missing or empty?';
  end if;
end $$;

commit;
