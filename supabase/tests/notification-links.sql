-- Run after smoke.sql on the disposable local database only.
-- 0139: a notification (and its email) links to the very item it is about,
-- so the button lands where the person acts — not on a list to search.
begin;
reset role;
set app.test_uid = '';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-0000000001a1', '10000000-0000-0000-0000-00000000000b', 'Link test job', 'open');
insert into public.candidates (id, full_name) values ('80000000-0000-0000-0000-0000000001a1', 'Link A');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key) values
  ('90000000-0000-0000-0000-0000000001a1', '70000000-0000-0000-0000-0000000001a1', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-0000000001a1', 'offer');
insert into public.offers (id, application_id, company_id) values
  ('a0000000-0000-0000-0000-0000000001a1', '90000000-0000-0000-0000-0000000001a1', '10000000-0000-0000-0000-00000000000b');
insert into public.job_status_requests (id, job_id, company_id, to_status, reason) values
  ('b0000000-0000-0000-0000-0000000001a1', '70000000-0000-0000-0000-0000000001a1', '10000000-0000-0000-0000-00000000000b', 'draft', 'Link test');
insert into public.approval_tasks (id, company_id, subject_type, subject_id, round, position, label, status) values
  ('c0000000-0000-0000-0000-0000000001a1', '10000000-0000-0000-0000-00000000000b', 'offer',
   'a0000000-0000-0000-0000-0000000001a1', 1, 1, 'Link step', 'open'),
  ('c0000000-0000-0000-0000-0000000001a2', '10000000-0000-0000-0000-00000000000b', 'job_status',
   'b0000000-0000-0000-0000-0000000001a1', 1, 1, 'Link step', 'open');

do $$
declare
  r uuid := 'd0000000-0000-0000-0000-0000000001a1';
  l uuid := 'e0000000-0000-0000-0000-0000000001a1';
begin
  -- An approval step: My approvals, that step.
  if app.deep_link('approval.task', '/hiring?tab=approvals', 'approval_task', 'c0000000-0000-0000-0000-0000000001a1')
     is distinct from '/hiring?tab=approvals&task=c0000000-0000-0000-0000-0000000001a1' then
    raise exception 'FAIL: approval.task link';
  end if;
  if app.deep_link('approval.overdue', '/hiring?tab=approvals', 'approval_task', 'c0000000-0000-0000-0000-0000000001a1')
     is distinct from '/hiring?tab=approvals&task=c0000000-0000-0000-0000-0000000001a1' then
    raise exception 'FAIL: approval.overdue link';
  end if;
  -- An escalation reaches HR, who may not hold the step: the item itself.
  if app.deep_link('approval.escalated', '/hiring?tab=approvals', 'approval_task', 'c0000000-0000-0000-0000-0000000001a1')
     is distinct from '/hiring/applications/90000000-0000-0000-0000-0000000001a1#candidate-offer' then
    raise exception 'FAIL: escalated offer link: %',
      app.deep_link('approval.escalated', '/hiring?tab=approvals', 'approval_task', 'c0000000-0000-0000-0000-0000000001a1');
  end if;
  if app.deep_link('approval.escalated', '/hiring?tab=approvals', 'approval_task', 'c0000000-0000-0000-0000-0000000001a2')
     is distinct from '/hiring/jobs/70000000-0000-0000-0000-0000000001a1' then
    raise exception 'FAIL: escalated job_status link';
  end if;
  -- A hiring request: approvers to My approvals, everyone else to its row.
  if app.deep_link('hiring.submitted', '/hiring', 'hiring_request', r)
     is distinct from '/hiring?tab=approvals&request=' || r then
    raise exception 'FAIL: hiring.submitted link';
  end if;
  if app.deep_link('hiring.decided', '/hiring', 'hiring_request', r)
     is distinct from '/hiring?tab=requests&request=' || r then
    raise exception 'FAIL: hiring.decided link';
  end if;
  -- An offer sent back: its author fixes it on the application.
  if app.deep_link('offer.returned', '/hiring?tab=applicants', 'offer', 'a0000000-0000-0000-0000-0000000001a1')
     is distinct from '/hiring/applications/90000000-0000-0000-0000-0000000001a1#candidate-offer' then
    raise exception 'FAIL: offer.returned link';
  end if;
  -- A leave request: the manager desk, that request.
  if app.deep_link('leave.requested', '/leave?tab=requests', 'leave_request', l)
     is distinct from '/leave?tab=requests&request=' || l then
    raise exception 'FAIL: leave.requested link';
  end if;
  -- A link that already names its item is left alone, and so is one with no item.
  if app.deep_link('stage.change', '/hiring/applications/x', 'application', l) is distinct from '/hiring/applications/x' then
    raise exception 'FAIL: a specific link was rewritten';
  end if;
  if app.deep_link('hiring.decided', '/hiring', 'hiring_request', null) is distinct from '/hiring' then
    raise exception 'FAIL: a link with no item was rewritten';
  end if;
  -- A task whose subject is gone still lands on My approvals.
  if app.deep_link('approval.escalated', '/hiring?tab=approvals', 'approval_task', l)
     is distinct from '/hiring?tab=approvals' then
    raise exception 'FAIL: a missing task did not fall back';
  end if;
end $$;

-- Through app.notify: the stored row (and so the email) carries the item link.
do $$
declare v_link text;
begin
  perform app.notify('20000000-0000-0000-0000-000000000001'::uuid, '10000000-0000-0000-0000-00000000000b'::uuid,
    'approval.task', 'Link test', null, '/hiring?tab=approvals', 'approval_task',
    'c0000000-0000-0000-0000-0000000001a1'::uuid, 'link-test');
  select n.link into v_link from public.notifications n where n.dedupe_key like 'link-test:%';
  if v_link is distinct from '/hiring?tab=approvals&task=c0000000-0000-0000-0000-0000000001a1' then
    raise exception 'FAIL: app.notify stored %', v_link;
  end if;
end $$;
rollback;

\echo 'notification-links: ok'
