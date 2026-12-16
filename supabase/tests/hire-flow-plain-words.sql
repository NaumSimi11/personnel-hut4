-- Run after smoke.sql on the disposable local database only.
-- 0148: someone who may not decide a step is told who can — never "Someone's to decide".
--   Omar (…03): employee, no grants. Bea (…05): Company HR in B. Alex (…01): jobs.approve in A.
begin;
reset role;
set app.test_uid = '';
insert into public.hiring_requests (id, company_id, title, status, headcount) values
  ('b0000000-0000-0000-0000-0000000014a1', '10000000-0000-0000-0000-00000000000b', 'Named step', 'submitted', 1),
  ('b0000000-0000-0000-0000-0000000014a2', '10000000-0000-0000-0000-00000000000a', 'Role step', 'submitted', 1);
update public.approval_tasks set status = 'superseded'
 where subject_type = 'request' and subject_id in ('b0000000-0000-0000-0000-0000000014a1', 'b0000000-0000-0000-0000-0000000014a2');
insert into public.approval_tasks (id, company_id, subject_type, subject_id, round, position, label, status, approver_id, capability) values
  ('c0000000-0000-0000-0000-0000000014a1', '10000000-0000-0000-0000-00000000000b', 'request',
   'b0000000-0000-0000-0000-0000000014a1', 9, 1, 'Bea only', 'open', '20000000-0000-0000-0000-000000000005', null),
  ('c0000000-0000-0000-0000-0000000014a2', '10000000-0000-0000-0000-00000000000a', 'request',
   'b0000000-0000-0000-0000-0000000014a2', 9, 1, 'Hiring approver', 'open', null, 'jobs.approve'),
  ('c0000000-0000-0000-0000-0000000014a3', '10000000-0000-0000-0000-00000000000a', 'request',
   'b0000000-0000-0000-0000-0000000014a2', 8, 1, 'Nobody holds this', 'superseded', null, null);

-- The words for each kind of step, straight from the helper.
do $$
declare v text;
begin
  v := app.task_deciders((select t from public.approval_tasks t where t.id = 'c0000000-0000-0000-0000-0000000014a1'));
  if v <> 'Bea HR' then raise exception 'FAIL: a named step should name Bea HR, got %', v; end if;
  v := app.task_deciders((select t from public.approval_tasks t where t.id = 'c0000000-0000-0000-0000-0000000014a2'));
  if v not like '%Alex Director%' then raise exception 'FAIL: a role step should name who holds the role, got %', v; end if;
  v := app.task_deciders((select t from public.approval_tasks t where t.id = 'c0000000-0000-0000-0000-0000000014a3'));
  if v <> 'the Nobody holds this' then raise exception 'FAIL: a step with nobody to name should name its label, got %', v; end if;
end $$;

set app.test_uid = '00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$
declare v_msg text;
begin
  begin
    perform public.decide_hiring_request('b0000000-0000-0000-0000-0000000014a1', 'approved');
    raise exception 'FAIL: Omar decided a step named to Bea';
  exception when insufficient_privilege then v_msg := sqlerrm;
  end;
  if v_msg <> 'Only Bea HR can decide this step.' then
    raise exception 'FAIL: named step said: %', v_msg;
  end if;

  begin
    perform public.decide_hiring_request('b0000000-0000-0000-0000-0000000014a2', 'approved');
    raise exception 'FAIL: Omar decided a step for jobs.approve holders';
  exception when insufficient_privilege then v_msg := sqlerrm;
  end;
  if v_msg like '%Someone%' or v_msg not like 'Only %Alex Director% can decide this step.' then
    raise exception 'FAIL: role step said: %', v_msg;
  end if;
end $$;
rollback;

\echo 'hire-flow-plain-words: ok'
