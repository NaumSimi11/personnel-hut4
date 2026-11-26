-- 0133: the General Administrator is the secretary (HR's review of v2.2, 26 Nov).
--
-- Ivana's notes on the v2.2 workflow: the General Administrator only follows
-- the hiring process. They hand over the card, the backpack and the equipment
-- when someone starts, and take the equipment back when someone leaves. HR
-- (Olivera and Ivana, platform admins) approves; the Recruiter sends the offer
-- and confirms the hire.
--
--   * The General Administrator role loses what 0129 and 0120 gave it beyond
--     following and equipment: approving requests and offers, reviewing
--     candidates, editing employment, managing access and integrations.
--   * HR comes back as a workflow owner ("HR"). A company's "hr" checklist
--     lines go to it, else to whoever started the checklist. A General
--     Administrator who is a platform admin is HR, not the secretary, and
--     moves to HR (Hut4: Ivana Frost).
--   * New checklist owner "general_admin": the starter kit (now "Equipment,
--     card and backpack handed over"), the return form and every "Return …"
--     line of a leaver. With no General Administrator named they go to the
--     IT owner, else to whoever started the checklist; naming one hands them
--     the open lines.
--   * Buddy and the first day are HR's (employment.edit); the buddy line
--     moves from the manager to HR. Did not start already needs employment.edit.
--   * The Recruiter (candidates.review) may confirm a hire and type the new
--     hire's location while doing it.
--   * The signed contract no longer blocks Confirm hire; an accepted offer
--     still does (0128).

begin;

-- ------------------------------------------- the General Administrator role
delete from public.preset_capabilities pc
 using public.permission_presets p
 where pc.preset_id = p.id and p.name = 'General Administrator' and p.company_id is null
   and pc.capability_key in ('access.manage', 'integration.manage', 'integration.view',
                             'jobs.approve', 'offer.approve', 'candidates.review', 'employment.edit');

delete from public.grant_capabilities gc
 using public.access_grants g, public.permission_presets p
 where gc.grant_id = g.id and g.source_preset_id = p.id
   and p.name = 'General Administrator' and p.company_id is null
   and gc.capability_key in ('access.manage', 'integration.manage', 'integration.view',
                             'jobs.approve', 'offer.approve', 'candidates.review', 'employment.edit');

-- ------------------------------------------------------------ HR as owner
insert into public.workflow_roles (key, label) values ('hr_owner', 'HR')
on conflict (key) do update set label = excluded.label;

insert into public.workflow_owners (company_id, role_key, person_id)
select wo.company_id, 'hr_owner', wo.person_id
  from public.workflow_owners wo
 where wo.role_key = 'general_admin'
   and exists (select 1 from public.platform_admins pa where pa.person_id = wo.person_id)
on conflict (company_id, role_key) do nothing;

delete from public.workflow_owners wo
 where wo.role_key = 'general_admin'
   and exists (select 1 from public.platform_admins pa where pa.person_id = wo.person_id);

-- ---------------------------------------------------- checklist line owners
alter table public.plan_tasks drop constraint plan_tasks_owner_role_check;
alter table public.plan_tasks add constraint plan_tasks_owner_role_check
  check (owner_role in ('hr', 'it', 'manager', 'employee', 'finance', 'general_admin'));
alter table public.template_tasks drop constraint template_tasks_default_owner_role_check;
alter table public.template_tasks add constraint template_tasks_default_owner_role_check
  check (default_owner_role in ('hr', 'it', 'manager', 'employee', 'finance', 'general_admin'));

create or replace function app.workflow_owner(p_company_id uuid, p_role text) returns uuid
language sql stable security definer set search_path = public as $$
  select wo.person_id from public.workflow_owners wo join public.people pe on pe.id = wo.person_id
   where wo.company_id = p_company_id and wo.role_key = p_role and pe.archived_at is null
$$;
revoke all on function app.workflow_owner(uuid, text) from public;

create or replace function app.owner_for_role(p_plan_id uuid, p_role text) returns uuid
language sql stable security definer set search_path = public as $$
  select case p_role
    when 'hr' then coalesce(app.workflow_owner(p.company_id, 'hr_owner'), p.hr_owner_id)
    when 'general_admin' then coalesce(app.workflow_owner(p.company_id, 'general_admin'),
                                       app.workflow_owner(p.company_id, 'it_owner'), p.hr_owner_id)
    -- The line is the person's own: "read the policies", "bring your ID".
    when 'employee' then p.person_id
    when 'manager' then (select ep.manager_id from public.employment_periods ep
                          where ep.id = p.employment_period_id)
    when 'it' then (select wo.person_id from public.workflow_owners wo
                     where wo.company_id = p.company_id and wo.role_key = 'it_owner')
    else null
  end
  from public.plans p where p.id = p_plan_id
$$;

-- Buddy: HR, or whoever holds the buddy line.
create or replace function app.may_pick_buddy(p_plan public.plans) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.has_capability(p_plan.company_id, 'employment.edit')
      or exists (select 1 from public.plan_tasks t
                  where t.plan_id = p_plan.id and t.task_key = 'buddy' and t.owner_id = app.current_person_id())
$$;

update public.template_tasks
   set default_owner_role = 'general_admin',
       title = case when title = 'Starter kit issued' then 'Equipment, card and backpack handed over' else title end
 where key = 'starter_kit';
update public.template_tasks set default_owner_role = 'general_admin' where key = 'return_form';
update public.template_tasks set default_owner_role = 'hr' where key = 'buddy';

update public.plan_tasks t
   set owner_role = 'general_admin',
       title = case when t.title = 'Starter kit issued' then 'Equipment, card and backpack handed over' else t.title end,
       owner_id = app.owner_for_role(t.plan_id, 'general_admin')
 where t.status in ('open', 'blocked')
   and (t.task_key in ('starter_kit', 'return_form') or (t.asset_id is not null and t.owner_role = 'it'));
update public.plan_tasks t
   set owner_role = 'hr', owner_id = app.owner_for_role(t.plan_id, 'hr')
 where t.status in ('open', 'blocked') and t.task_key = 'buddy';

-- Naming an owner hands them the company's open lines: IT and HR take those
-- nobody has; the General Administrator takes every open equipment line
-- (until then they sat with a stand-in).
create or replace function app.owner_takes_open_lines() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_line text := case new.role_key when 'it_owner' then 'it' when 'hr_owner' then 'hr'
                                         when 'general_admin' then 'general_admin' end;
begin
  if v_line is null or new.person_id is null then return new; end if;
  update public.plan_tasks t
     set owner_id = new.person_id
    from public.plans p
   where p.id = t.plan_id and p.company_id = new.company_id
     and t.owner_role = v_line and t.status in ('open', 'blocked')
     and (t.owner_id is null or v_line = 'general_admin');
  return new;
end $$;
revoke all on function app.owner_takes_open_lines() from public;
drop trigger t5_it_owner_takes_open_lines on public.workflow_owners;
create trigger t5_owner_takes_open_lines after insert or update of person_id on public.workflow_owners
  for each row execute function app.owner_takes_open_lines();

-- A line may belong to the General Administrator (equipment).
CREATE OR REPLACE FUNCTION public.add_plan_task(p_plan_id uuid, p_title text, p_owner_role text DEFAULT 'hr'::text, p_due_date date DEFAULT NULL::date, p_critical boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_plan record;
  v_phase text;
  v_id uuid;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_plan from public.plans where id = p_plan_id;
  if not found then
    raise exception 'Checklist not found.' using errcode = 'P0002';
  end if;
  if not app.has_capability(v_plan.company_id, 'tasks.assign') then
    raise exception 'Adding a task needs tasks.assign in this company.' using errcode = '42501';
  end if;
  if v_plan.status <> 'in_progress' then
    raise exception 'This checklist is closed.' using errcode = '22023';
  end if;
  if length(btrim(coalesce(p_title, ''))) < 2 then
    raise exception 'Enter what has to be done.' using errcode = '22023';
  end if;
  if coalesce(p_owner_role, 'hr') not in ('hr', 'it', 'manager', 'employee', 'finance', 'general_admin') then
    raise exception 'Unknown owner: %', p_owner_role using errcode = '22023';
  end if;
  -- The phase follows the due date relative to the anchor (start or last day).
  v_phase := case
    when v_plan.kind = 'onboarding' then
      case when p_due_date is null or p_due_date < v_plan.start_date then 'before_start'
           when p_due_date = v_plan.start_date then 'day_one'
           when p_due_date <= v_plan.start_date + 7 then 'week_one'
           else 'month_one' end
    else
      case when p_due_date is null or p_due_date < v_plan.start_date then 'before_last_day'
           when p_due_date = v_plan.start_date then 'last_day'
           else 'after_departure' end
  end;
  insert into public.plan_tasks (plan_id, title, owner_role, owner_id, phase_key, due_date, critical, sort_order)
    values (p_plan_id, btrim(p_title), coalesce(p_owner_role, 'hr'),
            app.owner_for_role(p_plan_id, coalesce(p_owner_role, 'hr')),
            v_phase, p_due_date, coalesce(p_critical, false),
            coalesce((select max(sort_order) from public.plan_tasks where plan_id = p_plan_id), 0) + 10)
    returning id into v_id;
  return jsonb_build_object('id', v_id, 'phase_key', v_phase);
end $function$;

CREATE OR REPLACE FUNCTION public.upsert_template_task(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_template uuid := nullif(p ->> 'template_id', '')::uuid;
  v_id uuid := nullif(p ->> 'id', '')::uuid;
  v_title text := btrim(coalesce(p ->> 'title', ''));
  v_role text := coalesce(nullif(btrim(p ->> 'owner_role'), ''), 'hr');
  v_phase text := nullif(btrim(coalesce(p ->> 'phase_key', '')), '');
  v_offset int;
  v_kind text;
  v_key text;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  if v_template is null or not app.can_edit_template(v_template) then
    raise exception 'Shaping this checklist needs tasks.assign in its company.' using errcode = '42501';
  end if;
  if length(v_title) < 2 then
    raise exception 'Enter what has to be done.' using errcode = '22023';
  end if;
  if v_role not in ('hr', 'it', 'manager', 'employee', 'finance', 'general_admin') then
    raise exception 'Unknown owner: %', v_role using errcode = '22023';
  end if;
  select kind into v_kind from public.task_templates where id = v_template;
  if v_phase is null or not exists (select 1 from public.plan_phases where key = v_phase) then
    raise exception 'Choose when it is due.' using errcode = '22023';
  end if;
  -- Onboarding phases are before_start/day_one/week_one/month_one; offboarding's are the last-day ones.
  if (v_kind = 'onboarding' and v_phase not in ('before_start', 'day_one', 'week_one', 'month_one'))
     or (v_kind = 'offboarding' and v_phase not in ('before_last_day', 'last_day', 'after_departure')) then
    raise exception 'That phase does not belong to a % checklist.', v_kind using errcode = '22023';
  end if;
  begin
    v_offset := coalesce((p ->> 'due_offset_days')::int, 0);
  exception when others then
    raise exception 'Days must be a whole number.' using errcode = '22023';
  end;
  if v_offset not between -60 and 120 then
    raise exception 'Days must be between -60 and 120.' using errcode = '22023';
  end if;

  if v_id is null then
    -- A line added back under the title of a retired keyed line regains that
    -- key, so the hook that ticks it (private_details, handover…) finds it.
    select key into v_key from public.template_tasks
      where template_id = v_template and archived_at is not null and key is not null
        and lower(title) = lower(v_title)
      order by archived_at desc limit 1;
    insert into public.template_tasks
        (template_id, key, title, description, default_owner_role, phase_key, due_offset_days, critical, requires_evidence, sort_order)
      values (v_template, v_key, v_title, nullif(btrim(coalesce(p ->> 'description', '')), ''), v_role, v_phase, v_offset,
              coalesce((p ->> 'critical')::boolean, false), coalesce((p ->> 'requires_evidence')::boolean, false),
              coalesce((select max(sort_order) from public.template_tasks where template_id = v_template), 0) + 10)
      returning id into v_id;
  else
    update public.template_tasks
       set title = v_title,
           description = nullif(btrim(coalesce(p ->> 'description', '')), ''),
           default_owner_role = v_role,
           phase_key = v_phase,
           due_offset_days = v_offset,
           critical = coalesce((p ->> 'critical')::boolean, critical),
           requires_evidence = coalesce((p ->> 'requires_evidence')::boolean, requires_evidence)
     where id = v_id and template_id = v_template and archived_at is null;
    if not found then
      raise exception 'That line is no longer on the checklist.' using errcode = 'P0002';
    end if;
  end if;
  return jsonb_build_object('id', v_id);
end $function$;

-- Each item the leaver still holds goes back to the General Administrator.
CREATE OR REPLACE FUNCTION app.add_equipment_tasks(p_plan_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_plan record;
  v_n int;
begin
  select * into v_plan from public.plans where id = p_plan_id;
  if not found or v_plan.kind <> 'offboarding' then return 0; end if;
  insert into public.plan_tasks
      (plan_id, asset_id, title, description, owner_role, owner_id, phase_key, due_date, critical, sort_order)
    select v_plan.id, a.id,
           format('Return %s · %s%s', a.asset_tag, t.label, coalesce(' ' || a.model, '')),
           'Equipment the person still holds; take it back and record its condition on the Equipment page.',
           'general_admin', app.owner_for_role(v_plan.id, 'general_admin'), 'last_day', v_plan.start_date, true,
           900 + row_number() over (order by a.asset_tag)
    from public.asset_assignments aa
    join public.assets a on a.id = aa.asset_id
    join public.asset_types t on t.key = a.type_key
    where aa.person_id = v_plan.person_id and aa.returned_at is null
      and not exists (select 1 from public.plan_tasks pt where pt.plan_id = v_plan.id and pt.asset_id = a.id);
  get diagnostics v_n = row_count;
  return v_n;
end $function$;

-- The Recruiter confirms the hire (the Recruiter role carries candidates.review).
CREATE OR REPLACE FUNCTION public.create_employee(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me uuid := app.current_person_id();
  v_app record;
  v_job record;
  v_candidate record;
  v_application uuid;
  v_company uuid;
  v_name text;
  v_preferred text;
  v_work_email text;
  v_personal_email text;
  v_phone text;
  v_title text;
  v_start date;
  v_type text;
  v_dept uuid;
  v_loc uuid;
  v_manager uuid;
  v_private jsonb := p -> 'private';
  v_pay jsonb := p -> 'pay';
  v_private_given boolean;
  v_pay_given boolean;
  v_start_plan boolean;
  v_person uuid;
  v_period uuid;
  v_plan uuid;
  v_comp uuid;
  v_status text;
  v_problems text[];
  v_contacts jsonb := '[]'::jsonb;
  v_bank jsonb;
  v_address jsonb;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  if p is null or jsonb_typeof(p) <> 'object' then
    raise exception 'Send the employee as an object.' using errcode = '22023';
  end if;

  v_name := btrim(coalesce(p ->> 'full_name', ''));
  v_preferred := nullif(btrim(coalesce(p ->> 'preferred_name', '')), '');
  v_work_email := lower(nullif(btrim(coalesce(p ->> 'work_email', '')), ''));
  v_personal_email := lower(nullif(btrim(coalesce(p ->> 'personal_email', '')), ''));
  v_phone := nullif(btrim(coalesce(p ->> 'phone', '')), '');
  v_title := btrim(coalesce(p ->> 'job_title', ''));
  v_type := nullif(btrim(coalesce(p ->> 'employment_type_key', '')), '');
  v_dept := nullif(p ->> 'department_id', '')::uuid;
  v_loc := nullif(p ->> 'location_id', '')::uuid;
  v_manager := nullif(p ->> 'manager_id', '')::uuid;
  v_application := nullif(p ->> 'application_id', '')::uuid;
  v_private_given := app.jsonb_has_values(v_private);
  v_pay_given := v_pay is not null and jsonb_typeof(v_pay) = 'object'
                 and nullif(btrim(coalesce(v_pay ->> 'amount', '')), '') is not null;

  -- Where the employment lands, and whether the caller may put it there.
  if v_application is not null then
    select * into v_app from public.applications where id = v_application for update;
    if not found then
      raise exception 'Application not found.' using errcode = 'P0002';
    end if;
    select * into v_job from public.jobs where id = v_app.job_id;
    v_company := v_job.company_id;
    if not (app.has_capability(v_company, 'employment.edit') or app.has_capability(v_company, 'candidates.review')) then
      raise exception 'Confirming a hire needs the Recruiter role or HR in this company.'
        using errcode = '42501';
    end if;
    if v_app.employment_period_id is not null then
      select person_id into v_person from public.employment_periods
        where id = v_app.employment_period_id;
      select id into v_plan from public.plans
        where employment_period_id = v_app.employment_period_id and kind = 'onboarding'
        limit 1;
      return jsonb_build_object(
        'person_id', v_person,
        'employment_period_id', v_app.employment_period_id,
        'plan_id', v_plan,
        'compensation_record_id', null,
        'already_hired', true);
    end if;
    if v_app.stage_key <> 'offer' or not v_app.in_play then
      raise exception 'Only applications at the offer stage can be confirmed as hires.';
    end if;
    select * into v_candidate from public.candidates where id = v_app.candidate_id;
    -- A hire always gets its checklist (blueprint §8), whatever the date.
    v_start_plan := true;
  else
    v_company := nullif(p ->> 'company_id', '')::uuid;
    if v_company is null then
      raise exception 'Choose the employing company.' using errcode = '22023';
    end if;
    if not app.has_capability(v_company, 'employment.edit') then
      raise exception 'Adding an employee requires employment.edit in this company.'
        using errcode = '42501';
    end if;
    v_start_plan := coalesce((p ->> 'start_onboarding')::boolean, true);
  end if;
  if not exists (select 1 from public.companies where id = v_company and archived_at is null) then
    raise exception 'That company is archived.' using errcode = '22023';
  end if;

  -- The sensitive parts are refused before anything is written.
  if v_private_given and not app.has_capability(v_company, 'personal.view') then
    raise exception 'Personal details need personal.view in this company.'
      using errcode = '42501';
  end if;
  if v_pay_given and not app.has_capability(v_company, 'salary.propose') then
    raise exception 'Proposing compensation requires salary.propose in this company.'
      using errcode = '42501';
  end if;

  -- Identity first, so the shape check can see the person for the manager loop.
  -- A hire attaches to the person the candidate's email already belongs to
  -- only when they hold no open employment — a rehire; a shared address never
  -- merges a new hire into a colleague's record.
  if v_application is not null then
    select p2.id into v_person from public.people p2
      where v_candidate.email is not null
        and (p2.work_email = v_candidate.email or p2.personal_email = v_candidate.email)
        and not exists (
          select 1 from public.employment_periods ep
          join public.employment_statuses es on es.key = ep.status
          where ep.person_id = p2.id and es.counts_as_employed)
      order by p2.created_at
      limit 1;
    -- The address they applied from stays personal unless the caller says otherwise.
    if v_work_email is null and v_personal_email is null and v_candidate.email is not null then
      v_personal_email := lower(v_candidate.email::text);
    end if;
  end if;

  v_problems := app.check_employee(p || jsonb_build_object('person_id', v_person), v_company);
  if cardinality(v_problems) > 0 then
    raise exception '%', v_problems[1] using errcode = '22023';
  end if;
  v_start := (p ->> 'start_date')::date;

  if v_person is null then
    begin
      insert into public.people (full_name, preferred_name, work_email, personal_email, phone)
        values (v_name, v_preferred, v_work_email, v_personal_email, v_phone)
        returning id into v_person;
    exception when unique_violation then
      raise exception 'A person with this work email already exists — open their record and add the employment there.'
        using errcode = '23505';
    end;
  else
    begin
      update public.people
         set preferred_name = coalesce(v_preferred, preferred_name),
             work_email = coalesce(v_work_email, work_email),
             personal_email = coalesce(v_personal_email, personal_email),
             phone = coalesce(v_phone, phone)
       where id = v_person;
    exception when unique_violation then
      raise exception 'Another person already has that work email.' using errcode = '23505';
    end;
  end if;

  v_status := case when v_start > current_date then 'pre_start' else 'active' end;
  begin
    insert into public.employment_periods
        (person_id, company_id, job_title, department_id, location_id,
         employment_type_key, manager_id, status, start_date)
      values (v_person, v_company, v_title, v_dept, v_loc, v_type, v_manager, v_status, v_start)
      returning id into v_period;
  exception when exclusion_violation then
    raise exception 'This person already has an employment period covering that date — end it first.'
      using errcode = '23P01';
  end;

  if v_application is not null then
    update public.applications
      set employment_period_id = v_period, stage_key = 'hired'
      where id = v_application;
    insert into public.application_events
        (application_id, kind, from_stage_key, to_stage_key, actor_id, body)
      values (v_application, 'stage_change', v_app.stage_key, 'hired', v_me, 'Hire confirmed');
  end if;

  if v_private_given then
    if nullif(btrim(coalesce(v_private ->> 'emergency_name', '')), '') is not null
       or nullif(btrim(coalesce(v_private ->> 'emergency_phone', '')), '') is not null then
      v_contacts := jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
        'name', nullif(btrim(coalesce(v_private ->> 'emergency_name', '')), ''),
        'relationship', nullif(btrim(coalesce(v_private ->> 'emergency_relationship', '')), ''),
        'phone', nullif(btrim(coalesce(v_private ->> 'emergency_phone', '')), ''))));
    end if;
    if nullif(btrim(coalesce(v_private ->> 'bank_name', '')), '') is not null
       or nullif(btrim(coalesce(v_private ->> 'bank_account_number', '')), '') is not null then
      v_bank := jsonb_strip_nulls(jsonb_build_object(
        'bank', nullif(btrim(coalesce(v_private ->> 'bank_name', '')), ''),
        'account_number', nullif(btrim(coalesce(v_private ->> 'bank_account_number', '')), '')));
    end if;
    if nullif(btrim(coalesce(v_private ->> 'address_line', '')), '') is not null then
      v_address := jsonb_build_object('line', btrim(v_private ->> 'address_line'));
    end if;
    insert into public.person_private_details
        (person_id, birth_date, address, national_id, bank_account, emergency_contacts, notes)
      values (v_person, nullif(v_private ->> 'birth_date', '')::date, v_address,
              nullif(btrim(coalesce(v_private ->> 'national_id', '')), ''),
              v_bank, v_contacts,
              nullif(btrim(coalesce(v_private ->> 'notes', '')), ''))
      on conflict (person_id) do update set
        birth_date = coalesce(excluded.birth_date, person_private_details.birth_date),
        address = coalesce(excluded.address, person_private_details.address),
        national_id = coalesce(excluded.national_id, person_private_details.national_id),
        bank_account = coalesce(excluded.bank_account, person_private_details.bank_account),
        emergency_contacts = case when excluded.emergency_contacts <> '[]'::jsonb
                                  then excluded.emergency_contacts
                                  else person_private_details.emergency_contacts end,
        notes = coalesce(excluded.notes, person_private_details.notes);
  end if;

  if v_pay_given then
    v_comp := (public.propose_compensation(
      v_period, (v_pay ->> 'amount')::numeric, v_pay ->> 'currency', lower(btrim(v_pay ->> 'pay_basis_key')), v_start,
      v_pay ->> 'note') ->> 'record_id')::uuid;
  end if;

  if v_start_plan then
    v_plan := app.start_onboarding_plan(v_person, v_company, v_period, v_start);
  end if;

  return jsonb_build_object(
    'person_id', v_person,
    'employment_period_id', v_period,
    'plan_id', v_plan,
    'compensation_record_id', v_comp,
    'already_hired', false);
end $function$;

-- ...and may type the new hire's location while doing it.
CREATE OR REPLACE FUNCTION public.ensure_location(p_company_id uuid, p_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_name text := regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g');
  v_id uuid;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  if not (app.has_capability(p_company_id, 'employment.edit') or app.has_capability(p_company_id, 'candidates.review')) then
    raise exception 'You need "Edit employment information" in this company.' using errcode = '42501';
  end if;
  if length(v_name) < 2 or length(v_name) > 80 then
    raise exception 'Type where they work, e.g. Skopje, Struga or Vilnius, Lithuania.' using errcode = '22023';
  end if;
  select id into v_id from public.locations
   where archived_at is null and (company_id = p_company_id or company_id is null)
     and lower(name) = lower(v_name)
   order by (company_id is null), name
   limit 1;
  if v_id is null then
    insert into public.locations (company_id, name) values (p_company_id, v_name)
    on conflict (company_id, name) do update set archived_at = null
    returning id into v_id;
  end if;
  return v_id;
end $function$;

-- HR confirms the first day (no longer the manager).
CREATE OR REPLACE FUNCTION public.confirm_first_day(p_period_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_p public.employment_periods;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_p from public.employment_periods where id = p_period_id for update;
  if not found then
    raise exception 'That employment no longer exists.' using errcode = '22023';
  end if;
  if not app.has_capability(v_p.company_id, 'employment.edit') then
    raise exception 'HR confirms the first day.' using errcode = '42501';
  end if;
  if v_p.status <> 'pre_start' then
    raise exception 'This employment is already %.', replace(v_p.status, '_', ' ') using errcode = '22023';
  end if;
  if v_p.start_date > current_date then
    raise exception 'The first day is %; confirm it on the day.', to_char(v_p.start_date, 'DD Mon YYYY') using errcode = '22023';
  end if;
  update public.employment_periods set status = 'active' where id = v_p.id;
  return jsonb_build_object('status', 'active');
end $function$;

-- The signed contract no longer has to be uploaded before the hire.
CREATE OR REPLACE FUNCTION public.answer_offer_by_token(p_token text, p_answer text, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_offer public.offers;
  v_reason text := nullif(trim(coalesce(p_reason, '')), '');
  v_title text;
  v_to uuid;
begin
  if p_answer not in ('accepted', 'declined') then
    raise exception 'Accept or decline the offer.' using errcode = '22023';
  end if;
  select * into v_offer from public.offers
   where p_token is not null and length(p_token) = 64 and candidate_token = p_token for update;
  if not found then
    raise exception 'This offer link is not valid.' using errcode = 'P0002';
  end if;
  if v_offer.status <> 'extended' then
    raise exception 'This offer has already been answered or withdrawn.' using errcode = '22023';
  end if;
  if v_offer.expires_on is not null and v_offer.expires_on < current_date then
    raise exception 'This offer expired on %. Please contact us.', to_char(v_offer.expires_on, 'DD Mon YYYY') using errcode = '22023';
  end if;
  if p_answer = 'declined' and v_reason is null then
    raise exception 'Tell us why you are declining — it helps us.' using errcode = '22023';
  end if;
  if length(coalesce(v_reason, '')) > 2000 then
    raise exception 'Keep the reason to 2,000 characters or fewer.' using errcode = '22023';
  end if;
  update public.offers
     set status = p_answer, answered_by_candidate_at = now(),
         accepted_at = case when p_answer = 'accepted' then now() else accepted_at end,
         decline_reason = case when p_answer = 'declined' then v_reason else decline_reason end
   where id = v_offer.id;
  update public.approval_tasks set status = 'superseded'
   where subject_type = 'offer' and subject_id = v_offer.id and status = 'open';

  select c.full_name || coalesce(' · ' || j.title, '') into v_title
    from public.applications a join public.candidates c on c.id = a.candidate_id
    left join public.jobs j on j.id = a.job_id where a.id = v_offer.application_id;
  for v_to in
    select x from (select v_offer.created_by as x
                   union select h from app.approvers_or_contacts(v_offer.company_id, 'offer.approve') h) s
     where x is not null
  loop
    perform app.notify(v_to, v_offer.company_id, 'offer.answered',
      case when p_answer = 'accepted' then 'Offer accepted: ' else 'Offer declined: ' end || coalesce(v_title, 'candidate'),
      case when p_answer = 'accepted'
           then 'Confirm the hire. Add the signed contract to the offer when you have it.'
           else 'Reason: ' || v_reason || ' · consider the next-ranked candidate.' end,
      '/hiring/applications/' || v_offer.application_id, 'offer', v_offer.id,
      'offer.answered:' || v_offer.id, true);
  end loop;
  return jsonb_build_object('status', p_answer);
end $function$;

-- ------------------------------------------------- the signed contract
drop trigger t4_hire_contract on public.applications;

commit;
