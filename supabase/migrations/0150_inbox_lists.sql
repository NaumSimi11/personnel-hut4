-- 0150 — a company inbox is a list of people, and Marketing has one (16 Dec).
--
-- HR (Ivana): "We need to add more users in the HR inbox. Also in IT maybe.
-- A list of people should get that HR email. Also we miss a marketing email
-- notification." And: review the "No IT or HR inbox" notice on Overview.
--
--   1. hr_notification_email, it_notification_email and the new
--      marketing_notification_email each hold up to ten addresses. Typed
--      with commas, semicolons or new lines, they are stored comma-separated,
--      trimmed, lower-case, once each (app.email_list). A wrong address is
--      refused by name. An old single address is a one-item list.
--   2. Everyone on a list gets those emails as well as the owner: the inbox
--      used to replace the owner's own address, now it is added to it.
--      notifications.email_to and handover_sends.to_email may therefore be a
--      list; the mail service sends to every address, once per message.
--   3. Marketing hears of job ads: a promotion asked for, or sent for review,
--      tells the Marketing owner (marketing_reviewer) and the Marketing list.
--      Nothing told Marketing before.
--   4. setup_gaps names an inbox only where nobody gets those emails — no
--      inbox and no live owner of that role. An inbox is optional when an
--      owner exists, so it is no longer a line on everyone's Overview.
--
-- Bodies copied from their latest versions: app.notify 0139,
-- app.notify_it_request 0121, app.notify_kit_issue 0094, app.handover_address
-- 0041, public.setup_gaps 0147.

begin;

-- ------------------------------------------------------------ the lists
/** The list, normalised: split on commas, semicolons and spaces; trimmed, lower-case, first occurrence kept; null when empty. */
create or replace function app.email_list(p_raw text) returns text
language sql immutable set search_path = public as $$
  select string_agg(a, ', ' order by n)
    from (select a, min(n) as n
            from (select lower(btrim(x)) as a, n
                    from regexp_split_to_table(coalesce(p_raw, ''), '[,;\s]+') with ordinality as t(x, n)) s
           where a <> ''
           group by a) d
$$;

/** What is wrong with a list, in a sentence; null when it may be saved. Same rules as shared/emailList.ts. */
create or replace function app.email_list_problem(p_raw text) returns text
language sql immutable set search_path = public as $$
  with items as (
    select lower(btrim(x)) as a, n
      from regexp_split_to_table(coalesce(p_raw, ''), '[,;\s]+') with ordinality as t(x, n)
     where btrim(x) <> '')
  select coalesce(
    (select '“' || a || '” is not an email address.' from items
      where a !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' order by n limit 1),
    (select 'At most 10 addresses — this has ' || count(distinct a) || '.' from items having count(distinct a) > 10))
$$;

alter table public.companies add column if not exists marketing_notification_email text;

alter table public.companies
  drop constraint if exists companies_hr_notification_email_check,
  drop constraint if exists companies_it_notification_email_check;

-- Typed as people type it, stored one way; a wrong address is named before the check sees it.
create or replace function app.normalise_company_inboxes() returns trigger
language plpgsql set search_path = public as $$
declare v_problem text;
begin
  v_problem := app.email_list_problem(new.hr_notification_email);
  if v_problem is not null then
    raise exception 'HR inbox: %', v_problem using errcode = 'check_violation';
  end if;
  v_problem := app.email_list_problem(new.it_notification_email);
  if v_problem is not null then
    raise exception 'IT inbox: %', v_problem using errcode = 'check_violation';
  end if;
  v_problem := app.email_list_problem(new.marketing_notification_email);
  if v_problem is not null then
    raise exception 'Marketing inbox: %', v_problem using errcode = 'check_violation';
  end if;
  new.hr_notification_email := app.email_list(new.hr_notification_email);
  new.it_notification_email := app.email_list(new.it_notification_email);
  new.marketing_notification_email := app.email_list(new.marketing_notification_email);
  return new;
end $$;

drop trigger if exists t0_normalise_inboxes on public.companies;
create trigger t0_normalise_inboxes before insert or update of hr_notification_email, it_notification_email, marketing_notification_email
  on public.companies for each row execute function app.normalise_company_inboxes();

-- What is stored already, the same way (only rows it changes).
update public.companies
   set hr_notification_email = hr_notification_email
 where hr_notification_email is distinct from app.email_list(hr_notification_email)
    or it_notification_email is distinct from app.email_list(it_notification_email);

alter table public.companies
  add constraint companies_hr_notification_email_check
    check (app.email_list_problem(hr_notification_email) is null and hr_notification_email is not distinct from app.email_list(hr_notification_email)),
  add constraint companies_it_notification_email_check
    check (app.email_list_problem(it_notification_email) is null and it_notification_email is not distinct from app.email_list(it_notification_email)),
  add constraint companies_marketing_notification_email_check
    check (app.email_list_problem(marketing_notification_email) is null and marketing_notification_email is not distinct from app.email_list(marketing_notification_email));

comment on column public.companies.hr_notification_email is 'HR inbox: up to ten addresses, comma-separated. Everyone listed gets the HR emails as well as the person they are for (0150).';
comment on column public.companies.it_notification_email is 'IT inbox: up to ten addresses, comma-separated. Everyone listed gets the IT emails as well as the IT owner (0150).';
comment on column public.companies.marketing_notification_email is 'Marketing inbox: up to ten addresses, comma-separated. Everyone listed gets the job-ad emails as well as the Marketing owner (0150).';

-- --------------------------------------------- an inbox is added, not swapped
/** Add a company list to one notification's addresses (it used to replace them). */
create or replace function app.add_inbox(p_dedupe_key text, p_inbox text) returns void
language sql security definer set search_path = public as $$
  update public.notifications
     set email_to = app.email_list(concat_ws(',', email_to, p_inbox)), email_status = 'pending'
   where dedupe_key = p_dedupe_key and app.email_list(p_inbox) is not null and email_status in ('pending', 'skipped')
$$;

-- 0139's app.notify: an HR-side notice goes to the person and to the HR list.
create or replace function app.notify(p_person_id uuid, p_company_id uuid, p_kind text, p_title text, p_body text,
  p_link text, p_entity_type text, p_entity_id uuid, p_dedupe_key text, p_hr_side boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare v_email text;
begin
  if p_person_id is null then return; end if;
  v_email := app.email_list(concat_ws(',',
    (select work_email::text from public.people where id = p_person_id and archived_at is null),
    case when p_hr_side then (select hr_notification_email from public.companies where id = p_company_id) end));
  insert into public.notifications (person_id, company_id, kind, title, body, link, entity_type, entity_id, dedupe_key, email_to, email_status)
  values (p_person_id, p_company_id, p_kind, p_title, p_body, app.deep_link(p_kind, p_link, p_entity_type, p_entity_id),
          p_entity_type, p_entity_id, p_dedupe_key || ':' || p_person_id,
          v_email, case when v_email is null then 'skipped' else 'pending' end)
  on conflict (dedupe_key) do nothing;
end $$;

-- 0041's handover address: the IT owner and the IT list, together.
create or replace function app.handover_address(r public.handover_recipients, p_period_id uuid, p_company_id uuid) returns text
language sql stable security definer set search_path = public as $$
  select case r.kind
    when 'email' then r.email
    when 'person' then (select p.work_email::text from public.people p where p.id = r.person_id and p.archived_at is null)
    when 'role' then case
      when r.role_key = 'manager' then (select m.work_email::text from public.employment_periods ep join public.people m on m.id = ep.manager_id where ep.id = p_period_id)
      when r.role_key = 'it_owner' then app.email_list(concat_ws(',',
        (select p.work_email::text from public.workflow_owners w join public.people p on p.id = w.person_id where w.company_id = p_company_id and w.role_key = 'it_owner'),
        (select it_notification_email from public.companies where id = p_company_id)))
      else (select p.work_email::text from public.workflow_owners w join public.people p on p.id = w.person_id where w.company_id = p_company_id and w.role_key = r.role_key)
    end
  end
$$;

-- 0121's IT request notice: the IT owner and the IT list.
create or replace function app.notify_it_request() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_who text := app.person_name(new.person_id);
  v_it uuid := (select person_id from public.workflow_owners where company_id = new.company_id and role_key = 'it_owner');
  v_ga uuid := (select person_id from public.workflow_owners where company_id = new.company_id and role_key = 'general_admin');
  v_it_mail text := (select it_notification_email from public.companies where id = new.company_id);
begin
  if tg_op = 'INSERT' then
    if v_it is not null and v_it is distinct from new.requested_by then
      perform app.notify(v_it, new.company_id, 'it.requested', 'IT request for ' || v_who || ': ' || new.title,
        coalesce('Due ' || to_char(new.due_at, 'DD Mon YYYY'), 'No due date') || ' · ' || new.kind,
        '/companies/' || new.company_id || '?tab=equipment', 'it_request', new.id, 'it.requested:' || new.id);
      perform app.add_inbox('it.requested:' || new.id || ':' || v_it, v_it_mail);
    end if;
    return new;
  end if;
  if new.status is not distinct from old.status then return new; end if;
  if new.status = 'blocked' and v_ga is not null then
    perform app.notify(v_ga, new.company_id, 'it.blocked', 'IT request blocked for ' || v_who || ': ' || new.title,
      coalesce(new.blocked_reason, ''), '/companies/' || new.company_id || '?tab=equipment', 'it_request', new.id, 'it.blocked:' || new.id || ':' || now(), true);
  elsif new.status = 'done' and new.requested_by is not null then
    perform app.notify(new.requested_by, new.company_id, 'it.done', 'IT request done for ' || v_who || ': ' || new.title,
      'by ' || app.person_name(coalesce(new.assignee_id, app.current_person_id())), '/people/' || new.person_id, 'it_request', new.id, 'it.done:' || new.id);
  end if;
  return new;
end $$;

-- 0094's kit notice: the IT owner and the IT list.
create or replace function app.notify_kit_issue(p_request_id uuid, p_asset_id uuid, p_assignment_id uuid, p_me uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_r record;
  v_a record;
  v_plan record;
  v_holder uuid;
  v_holder_company uuid;
  v_inbox text;
  v_what text;
  v_where text;
  v_link text;
begin
  select r.id, r.company_id, r.person_id, r.plan_task_id, co.name as company_name, app.person_name(r.person_id) as hire
    into v_r
    from public.it_requests r join public.companies co on co.id = r.company_id
   where r.id = p_request_id;
  select a.asset_tag, a.model, a.serial_number, a.company_id, t.label as type_label,
         coalesce(co.name, 'the shared pool') as owner_name, l.name as location
    into v_a
    from public.assets a
    left join public.asset_types t on t.key = a.type_key
    left join public.companies co on co.id = a.company_id
    left join public.locations l on l.id = a.location_id
   where a.id = p_asset_id;
  select p.id, p.start_date into v_plan
    from public.plan_tasks pt join public.plans p on p.id = pt.plan_id
   where pt.id = v_r.plan_task_id;

  v_what := concat_ws(' · ', v_a.asset_tag, v_a.model, v_a.type_label,
                      case when v_a.serial_number is not null then 'serial ' || v_a.serial_number end);
  v_where := v_a.owner_name || '''s' || coalesce(', kept at ' || v_a.location, ', no location recorded');
  v_link := case when v_plan.id is not null then '/onboarding/' || v_plan.id else '/people/' || v_r.person_id end;

  -- Whoever keeps the stock, else whoever looks after the hire's company.
  v_holder := case when v_a.company_id is not null then app.it_owner_of(v_a.company_id) end;
  v_holder_company := v_a.company_id;
  if v_holder is null then
    v_holder := app.it_owner_of(v_r.company_id);
    v_holder_company := v_r.company_id;
  end if;
  if v_holder is not null and v_holder is distinct from p_me then
    perform app.notify(v_holder, v_holder_company, 'equipment.kit_issued',
      'Hand over ' || v_a.asset_tag || ' to ' || v_r.hire,
      v_what || ' (' || v_where || ') · starter kit for ' || v_r.hire || ', ' || v_r.company_name
        || coalesce(', starts ' || to_char(v_plan.start_date, 'DD Mon YYYY'), ''),
      v_link, 'asset_assignment', p_assignment_id, 'equipment.kit_issued:' || p_assignment_id);
    v_inbox := (select it_notification_email from public.companies where id = v_holder_company);
    if v_inbox is not null then
      perform app.add_inbox('equipment.kit_issued:' || p_assignment_id || ':' || v_holder, v_inbox);
    end if;
  end if;

  if v_r.person_id is distinct from p_me then
    perform app.notify(v_r.person_id, v_r.company_id, 'equipment.kit_yours',
      'Your starter kit: ' || concat_ws(' · ', v_a.asset_tag, v_a.model),
      v_what || coalesce(' · kept at ' || v_a.location, '')
        || coalesce(' · ' || app.person_name(v_holder) || ' hands it over', ''),
      '/me', 'asset_assignment', p_assignment_id, 'equipment.kit_yours:' || p_assignment_id);
  end if;
end $$;

-- ------------------------------------------------------ Marketing hears
-- A job ad asked for, or sent for review, tells the Marketing owner and the
-- Marketing list. Not the person who did it.
create or replace function app.notify_promotion() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_owner uuid := (select w.person_id from public.workflow_owners w join public.people p on p.id = w.person_id
                    where w.company_id = new.company_id and w.role_key = 'marketing_reviewer' and p.archived_at is null);
  v_job text := coalesce((select title from public.jobs where id = new.job_id), 'a job');
  v_key text;
begin
  if new.status not in ('requested', 'in_review') then return new; end if;
  if tg_op = 'UPDATE' and new.status is not distinct from old.status then return new; end if;
  if v_owner is null or v_owner is not distinct from app.current_person_id() then return new; end if;
  v_key := 'promotion.' || new.status || ':' || new.id || ':' || extract(epoch from now());
  perform app.notify(v_owner, new.company_id, 'promotion.' || new.status,
    case new.status when 'requested' then 'Job ad to write: ' else 'Job ad to review: ' end || v_job,
    case new.status
      when 'requested' then 'Asked by ' || app.person_name(coalesce(new.requested_by, app.current_person_id()))
      else 'Drafted by ' || app.person_name(coalesce(new.drafted_by, app.current_person_id())) end,
    '/hiring/jobs/' || new.job_id || '?tab=setup', 'promotion', new.id, v_key);
  perform app.add_inbox(v_key || ':' || v_owner,
    (select marketing_notification_email from public.companies where id = new.company_id));
  return new;
end $$;

drop trigger if exists t9_notify_marketing on public.promotions;
create trigger t9_notify_marketing after insert or update of status on public.promotions
  for each row execute function app.notify_promotion();

-- ------------------------------------------------------------- setup_gaps
-- 0147's body; an inbox is named only where nobody gets those emails.
create or replace function public.setup_gaps() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_admin boolean := app.is_admin();
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'can_fix', v_admin,
    'companies', coalesce((
      select jsonb_agg(g order by g->>'company_name')
        from (
          select jsonb_build_object(
                   'company_id', c.id,
                   'company_name', c.name,
                   'missing_roles', to_jsonb(array_remove(array[
                     case when not app.has_live_owner(c.id, 'it_owner') then 'it_owner' end,
                     case when not app.has_live_owner(c.id, 'general_admin') then 'general_admin' end], null)),
                   'missing_inboxes', to_jsonb(array_remove(array[
                     case when c.it_notification_email is null and not app.has_live_owner(c.id, 'it_owner') then 'it' end,
                     case when c.hr_notification_email is null and not app.has_live_owner(c.id, 'hr_owner') then 'hr' end,
                     case when c.marketing_notification_email is null and not app.has_live_owner(c.id, 'marketing_reviewer') then 'marketing' end], null))) as g
            from public.companies c
           where c.archived_at is null
             and (v_admin or app.has_capability(c.id, 'employment.edit'))
        ) x
       where jsonb_array_length(g->'missing_roles') > 0 or jsonb_array_length(g->'missing_inboxes') > 0), '[]'::jsonb));
end $$;

revoke all on function public.setup_gaps() from public, anon;
grant execute on function public.setup_gaps() to authenticated;

-- app.email_list and app.email_list_problem stay callable: the companies checks run as whoever saves.
revoke all on function app.normalise_company_inboxes(), app.add_inbox(text, text), app.notify_promotion() from public;
revoke all on function app.it_owner_of(uuid), app.notify_kit_issue(uuid, uuid, uuid, uuid) from public;

commit;
