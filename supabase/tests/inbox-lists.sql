-- Run after smoke.sql on the disposable local database only.
-- 0150 (16 Dec, HR): each company inbox — HR, IT and the new Marketing one — is a
-- list of up to ten addresses; everyone listed gets those emails as well as the
-- owner; Overview names an inbox only where those emails reach nobody.
--   Company A (…0a); Alex (…01) alex@a.test, Fiona (…02) fiona@a.test, Ada (…04) admin.
begin;
reset role;
set app.test_uid = '';
update public.people set work_email = 'alex@a.test', archived_at = null where id = '20000000-0000-0000-0000-000000000001';
update public.people set work_email = 'fiona@a.test', archived_at = null where id = '20000000-0000-0000-0000-000000000002';

-- 1. Typed with commas, semicolons or new lines; stored trimmed, lower-case, once each.
update public.companies
   set hr_notification_email = E' HR@a.test; ana@a.test,\nhr@a.test ',
       it_notification_email = 'it@a.test',
       marketing_notification_email = 'Mk@a.test;mk2@a.test'
 where id = '10000000-0000-0000-0000-00000000000a';
do $$
declare c public.companies;
begin
  select * into c from public.companies where id = '10000000-0000-0000-0000-00000000000a';
  if c.hr_notification_email is distinct from 'hr@a.test, ana@a.test' then
    raise exception 'FAIL: the HR list is not normalised: %', c.hr_notification_email;
  end if;
  if c.it_notification_email is distinct from 'it@a.test' then
    raise exception 'FAIL: a single address is no longer a one-item list: %', c.it_notification_email;
  end if;
  if c.marketing_notification_email is distinct from 'mk@a.test, mk2@a.test' then
    raise exception 'FAIL: the marketing list is not normalised: %', c.marketing_notification_email;
  end if;
end $$;

-- An empty field is no inbox.
do $$
begin
  update public.companies set it_notification_email = ' ; ' where id = '10000000-0000-0000-0000-00000000000a';
  if (select it_notification_email from public.companies where id = '10000000-0000-0000-0000-00000000000a') is not null then
    raise exception 'FAIL: an empty list is stored';
  end if;
  update public.companies set it_notification_email = 'it@a.test' where id = '10000000-0000-0000-0000-00000000000a';
end $$;

-- 2. A wrong address is named; more than ten is refused.
do $$
begin
  begin
    update public.companies set hr_notification_email = 'hr@a.test, ana.a.test' where id = '10000000-0000-0000-0000-00000000000a';
    raise exception 'FAIL: a bad address was saved';
  exception when check_violation then
    if sqlerrm not like '%ana.a.test%' then raise exception 'FAIL: the bad address is not named: %', sqlerrm; end if;
  end;
  begin
    update public.companies set marketing_notification_email =
      (select string_agg('p' || i || '@a.test', ',') from generate_series(1, 11) i)
     where id = '10000000-0000-0000-0000-00000000000a';
    raise exception 'FAIL: eleven addresses were saved';
  exception when check_violation then
    if sqlerrm not like '%At most 10%' then raise exception 'FAIL: the cap is not explained: %', sqlerrm; end if;
  end;
end $$;

-- 3. An HR-side notice goes to the person and to everyone on the HR list.
delete from public.notifications where dedupe_key like 'inbox-test:%';
select app.notify('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-00000000000a', 'leave.requested',
  'Leave request from Test', 'x', '/leave?tab=requests', null, null, 'inbox-test:1', true);
select app.notify('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000000a', 'leave.decided',
  'Your leave', 'x', '/me', null, null, 'inbox-test:2', false);
do $$
begin
  if (select email_to from public.notifications where dedupe_key = 'inbox-test:1:20000000-0000-0000-0000-000000000001')
     is distinct from 'alex@a.test, hr@a.test, ana@a.test' then
    raise exception 'FAIL: the HR notice did not go to the person and the whole HR list: %',
      (select email_to from public.notifications where dedupe_key = 'inbox-test:1:20000000-0000-0000-0000-000000000001');
  end if;
  if (select email_to from public.notifications where dedupe_key = 'inbox-test:2:20000000-0000-0000-0000-000000000002')
     is distinct from 'fiona@a.test' then
    raise exception 'FAIL: a person''s own notice reached the HR list';
  end if;
end $$;

-- 4. A job ad to write or to review tells the Marketing owner and the Marketing list.
insert into public.workflow_owners (company_id, role_key, person_id) values
  ('10000000-0000-0000-0000-00000000000a', 'marketing_reviewer', '20000000-0000-0000-0000-000000000002')
  on conflict (company_id, role_key) do update set person_id = excluded.person_id;
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000150', '10000000-0000-0000-0000-00000000000a', 'Inbox Tester', 'open');
insert into public.promotions (id, job_id, company_id, channel_key, brief) values
  ('a0000000-0000-0000-0000-000000000150', '70000000-0000-0000-0000-000000000150', '10000000-0000-0000-0000-00000000000a', 'linkedin', '{}');
update public.promotions set status = 'draft', copy = 'Come work with us' where id = 'a0000000-0000-0000-0000-000000000150';
update public.promotions set status = 'in_review' where id = 'a0000000-0000-0000-0000-000000000150';
do $$
declare n record;
begin
  select * into n from public.notifications
   where kind = 'promotion.requested' and entity_id = 'a0000000-0000-0000-0000-000000000150';
  if n.person_id is distinct from '20000000-0000-0000-0000-000000000002'
     or n.email_to is distinct from 'fiona@a.test, mk@a.test, mk2@a.test'
     or n.title not like '%Inbox Tester%'
     or n.link is distinct from '/hiring/jobs/70000000-0000-0000-0000-000000000150?tab=setup' then
    raise exception 'FAIL: the job ad request did not reach Marketing: %', row_to_json(n);
  end if;
  select * into n from public.notifications
   where kind = 'promotion.in_review' and entity_id = 'a0000000-0000-0000-0000-000000000150';
  if n.email_to is distinct from 'fiona@a.test, mk@a.test, mk2@a.test' then
    raise exception 'FAIL: the job ad review did not reach Marketing: %', row_to_json(n);
  end if;
  if (select count(*) from public.notifications where entity_id = 'a0000000-0000-0000-0000-000000000150') <> 2 then
    raise exception 'FAIL: a draft step notified Marketing';
  end if;
end $$;

-- 5. Overview names an inbox only where nobody gets those emails: no inbox and no owner.
delete from public.workflow_owners where company_id = '10000000-0000-0000-0000-00000000000a'
   and role_key in ('hr_owner', 'it_owner', 'marketing_reviewer');
insert into public.workflow_owners (company_id, role_key, person_id) values
  ('10000000-0000-0000-0000-00000000000a', 'hr_owner', '20000000-0000-0000-0000-000000000001');
update public.companies set hr_notification_email = null, it_notification_email = 'it@a.test', marketing_notification_email = null
 where id = '10000000-0000-0000-0000-00000000000a';
set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
do $$
declare a jsonb;
begin
  select g into a from jsonb_array_elements(public.setup_gaps()->'companies') g
   where g->>'company_id' = '10000000-0000-0000-0000-00000000000a';
  -- HR: an owner, no inbox → fine. IT: an inbox, no owner → fine. Marketing: neither → named.
  if a->'missing_inboxes' is distinct from '["marketing"]'::jsonb then
    raise exception 'FAIL: inboxes named where an owner or inbox exists: %', a;
  end if;
end $$;
reset role;
set app.test_uid = '';
delete from public.workflow_owners where company_id = '10000000-0000-0000-0000-00000000000a' and role_key = 'hr_owner';
update public.companies set it_notification_email = null where id = '10000000-0000-0000-0000-00000000000a';
set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
do $$
declare a jsonb;
begin
  select g into a from jsonb_array_elements(public.setup_gaps()->'companies') g
   where g->>'company_id' = '10000000-0000-0000-0000-00000000000a';
  if a->'missing_inboxes' is distinct from '["it", "hr", "marketing"]'::jsonb then
    raise exception 'FAIL: with no owner and no inbox every one is named: %', a;
  end if;
end $$;
reset role;
rollback;

\echo 'inbox-lists: ok'
