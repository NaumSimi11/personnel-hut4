-- Run after smoke.sql on the disposable local database only.
-- 0143: the platform admin is let through where a check asked for one particular person.
--   Ada (…04): platform admin. Omar (…03): employee, no grants. Bea (…05): Company HR in B.
begin;
reset role;
set app.test_uid = '';
-- A step named to Bea alone (no capability), and a task between Omar and Bea.
insert into public.hiring_requests (id, company_id, title, status, headcount) values
  ('b0000000-0000-0000-0000-0000000005a1', '10000000-0000-0000-0000-00000000000b', 'Named step', 'submitted', 1);
update public.approval_tasks set status = 'superseded'
 where subject_type = 'request' and subject_id = 'b0000000-0000-0000-0000-0000000005a1';
insert into public.approval_tasks (id, company_id, subject_type, subject_id, round, position, label, status, approver_id, capability) values
  ('c0000000-0000-0000-0000-0000000005a1', '10000000-0000-0000-0000-00000000000b', 'request',
   'b0000000-0000-0000-0000-0000000005a1', 9, 1, 'Bea only', 'open', '20000000-0000-0000-0000-000000000005', null);
insert into public.tasks (id, person_id, title, created_by) values
  ('d0000000-0000-0000-0000-0000000005a1', '20000000-0000-0000-0000-000000000003', 'Omar''s own task', '20000000-0000-0000-0000-000000000003');

set app.test_uid = '00000000-0000-0000-0000-000000000004';
do $$ begin
  if not app.may_edit_task('d0000000-0000-0000-0000-0000000005a1') then
    raise exception 'FAIL: the admin may not edit someone else''s task';
  end if;
end $$;
set role authenticated;
do $$ begin
  if not exists (select 1 from jsonb_array_elements(public.my_approvals()) e where e->>'id' = 'c0000000-0000-0000-0000-0000000005a1') then
    raise exception 'FAIL: the admin does not see a step named to someone else';
  end if;
  if not exists (select 1 from public.tasks where id = 'd0000000-0000-0000-0000-0000000005a1') then
    raise exception 'FAIL: the admin does not see someone else''s task';
  end if;
  if not exists (select 1 from public.hr_people('10000000-0000-0000-0000-00000000000b') where id = '20000000-0000-0000-0000-000000000004') then
    raise exception 'FAIL: the admin cannot receive an equipment return';
  end if;
end $$;

-- Nobody else gains anything: Omar still sees neither.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
do $$ begin
  if exists (select 1 from public.tasks where id = 'd0000000-0000-0000-0000-0000000005a1') then
    raise exception 'FAIL: HR sees a personal task that is not theirs';
  end if;
end $$;
rollback;

\echo 'admin-can-do-everything: ok'
