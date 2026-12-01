-- 0139 — a notification links to the item it is about (1 Dec).
--
-- Approval, hiring-request and leave notifications (and so their emails)
-- linked to a list — /hiring, /hiring?tab=approvals, /leave?tab=requests —
-- and the person had to find the item. Every notification already names its
-- item (entity_type, entity_id), so app.notify now turns such a list link
-- into the item's own link. The callers stay as they are; a link that already
-- names its item is never touched.
--
--   approval step (task, overdue)  -> My approvals, that step
--   approval escalated (to HR)     -> the item: request row / offer / job
--   hiring request submitted       -> My approvals, that request
--   other hiring-request news      -> Hiring requests, that row
--   offer sent back                -> the application's offer card
--   leave request / ask to cancel  -> the manager desk, that request

begin;

-- Where a subject of an approval is acted on outside My approvals.
create or replace function app.subject_link(p_subject_type text, p_subject_id uuid) returns text
language sql stable security definer set search_path = public as $$
  select case p_subject_type
    when 'request' then '/hiring?tab=requests&request=' || p_subject_id
    when 'offer' then (select '/hiring/applications/' || o.application_id || '#candidate-offer'
                         from public.offers o where o.id = p_subject_id)
    when 'job_status' then (select '/hiring/jobs/' || j.job_id
                              from public.job_status_requests j where j.id = p_subject_id)
  end
$$;

create or replace function app.deep_link(p_kind text, p_link text, p_entity_type text, p_entity_id uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare v_task public.approval_tasks;
begin
  if p_entity_id is null then return p_link; end if;
  if p_link = '/hiring?tab=approvals' and p_entity_type = 'approval_task' then
    if p_kind <> 'approval.escalated' then
      return '/hiring?tab=approvals&task=' || p_entity_id;
    end if;
    select * into v_task from public.approval_tasks where id = p_entity_id;
    return coalesce(app.subject_link(v_task.subject_type, v_task.subject_id), p_link);
  end if;
  if p_link = '/hiring' and p_entity_type = 'hiring_request' then
    return case when p_kind = 'hiring.submitted'
                then '/hiring?tab=approvals&request=' || p_entity_id
                else '/hiring?tab=requests&request=' || p_entity_id end;
  end if;
  if p_link = '/hiring?tab=applicants' and p_entity_type = 'offer' then
    return coalesce(app.subject_link('offer', p_entity_id), p_link);
  end if;
  if p_link = '/leave?tab=requests' and p_entity_type = 'leave_request' then
    return '/leave?tab=requests&request=' || p_entity_id;
  end if;
  return p_link;
end $$;

-- 0034's app.notify, with the link passed through app.deep_link.
create or replace function app.notify(p_person_id uuid, p_company_id uuid, p_kind text, p_title text, p_body text,
  p_link text, p_entity_type text, p_entity_id uuid, p_dedupe_key text, p_hr_side boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare v_email text;
begin
  if p_person_id is null then return; end if;
  v_email := case when p_hr_side then (select hr_notification_email from public.companies where id = p_company_id) end;
  if v_email is null then
    select work_email into v_email from public.people where id = p_person_id and archived_at is null;
  end if;
  insert into public.notifications (person_id, company_id, kind, title, body, link, entity_type, entity_id, dedupe_key, email_to, email_status)
  values (p_person_id, p_company_id, p_kind, p_title, p_body, app.deep_link(p_kind, p_link, p_entity_type, p_entity_id),
          p_entity_type, p_entity_id, p_dedupe_key || ':' || p_person_id,
          v_email, case when v_email is null then 'skipped' else 'pending' end)
  on conflict (dedupe_key) do nothing;
end $$;

-- Notifications already sent get the same links in the bell.
update public.notifications
   set link = app.deep_link(kind, link, entity_type, entity_id)
 where link in ('/hiring', '/hiring?tab=approvals', '/hiring?tab=applicants', '/leave?tab=requests')
   and entity_id is not null;

commit;
