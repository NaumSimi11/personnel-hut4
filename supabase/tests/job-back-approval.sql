-- Run after smoke.sql on the disposable local database only.
-- 0138: a job past Ready goes back to Draft or Ready only through an approval,
-- routed like the hiring request and decided from My approvals.
--   Bea (…05): Company HR in B — jobs.edit, no jobs.approve. She asks.
--   Ada (…04): platform admin. She decides.
--   Omar (…03): no grants in B.
begin;
reset role;
set app.test_uid = '';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000e01', '10000000-0000-0000-0000-00000000000b', 'Back test job', 'open'),
  ('70000000-0000-0000-0000-000000000e02', '10000000-0000-0000-0000-00000000000b', 'Back test job two', 'open'),
  ('70000000-0000-0000-0000-000000000e03', '10000000-0000-0000-0000-00000000000b', 'Back test ready', 'ready');

set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000005';

-- A direct move back is refused, even for someone who may edit the job.
do $$ begin
  begin
    update public.jobs set status = 'draft' where id = '70000000-0000-0000-0000-000000000e01';
    raise exception 'FAIL: an open job went straight back to draft';
  exception when others then
    if sqlerrm <> 'Moving a job back to Draft or Ready needs approval.' then raise; end if;
  end;
  begin
    update public.jobs set status = 'ready' where id = '70000000-0000-0000-0000-000000000e01';
    raise exception 'FAIL: an open job went straight back to ready';
  exception when others then
    if sqlerrm <> 'Moving a job back to Draft or Ready needs approval.' then raise; end if;
  end;
end $$;

-- Ready -> Draft stays a direct move.
update public.jobs set status = 'draft' where id = '70000000-0000-0000-0000-000000000e03';
do $$ begin
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000e03') = 'draft', 'ready -> draft is direct';
end $$;

-- Refusals when asking.
do $$ begin
  begin
    perform public.request_job_back('70000000-0000-0000-0000-000000000e01', 'draft', '   ');
    raise exception 'FAIL: a blank reason was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.request_job_back('70000000-0000-0000-0000-000000000e01', 'draft', repeat('x', 2001));
    raise exception 'FAIL: a reason over 2,000 characters was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.request_job_back('70000000-0000-0000-0000-000000000e01', 'open', 'Wrong target');
    raise exception 'FAIL: a target other than draft/ready was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.request_job_back('70000000-0000-0000-0000-000000000e03', 'draft', 'Already draft');
    raise exception 'FAIL: a draft job was asked back';
  exception when invalid_parameter_value then null;
  end;
end $$;

-- Ask: a pending request, an open task on the request route; a second ask is refused.
select set_config('app.back_req',
  public.request_job_back('70000000-0000-0000-0000-000000000e01', 'draft', 'The brief changed')::text, false);
do $$
declare v_req public.job_status_requests;
begin
  select * into v_req from public.job_status_requests where id = current_setting('app.back_req')::uuid;
  assert v_req.status = 'pending' and v_req.to_status = 'draft' and v_req.reason = 'The brief changed',
    'the request is pending, to draft, with its reason';
  assert v_req.requested_by = '20000000-0000-0000-0000-000000000005', 'the requester is recorded';
  assert (app.current_task('job_status', v_req.id)).capability = 'jobs.approve', 'routed like a hiring request';
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000e01') = 'open', 'the job waits';
  begin
    perform public.request_job_back('70000000-0000-0000-0000-000000000e01', 'ready', 'Again');
    raise exception 'FAIL: a second pending request was accepted';
  exception when invalid_parameter_value then null;
  end;
end $$;

-- Someone without jobs.edit cannot ask.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
do $$ begin
  begin
    perform public.request_job_back('70000000-0000-0000-0000-000000000e02', 'draft', 'Not mine');
    raise exception 'FAIL: a person without jobs.edit asked';
  exception when insufficient_privilege then null;
  end;
end $$;

-- Bea (no jobs.approve) cannot decide: 42501.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
do $$ begin
  begin
    perform public.decide_approval((app.current_task('job_status', current_setting('app.back_req')::uuid)).id, 'approved', null);
    raise exception 'FAIL: a person without jobs.approve decided';
  exception when insufficient_privilege then null;
  end;
end $$;

-- The admin sees it in My approvals, titled and with its reason, and approves it.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
do $$
declare v_item jsonb; v_res jsonb;
begin
  select e into v_item from jsonb_array_elements(public.my_approvals()) e
   where e->>'subject_id' = current_setting('app.back_req');
  assert v_item is not null, 'the admin sees the job back request in My approvals';
  assert v_item->>'title' = 'Job back to Draft: Back test job', format('title: %s', v_item->>'title');
  assert v_item->'detail'->>'reason' = 'The brief changed', 'the reason is the detail';
  assert v_item->'detail'->>'to_status' = 'draft', 'the target is in the detail';
  assert v_item->'detail'->>'requester' = 'Bea HR', 'the requester is named';
  v_res := public.decide_approval((v_item->>'id')::uuid, 'approved', null);
  assert v_res->>'subject_status' = 'approved', format('result: %s', v_res);
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000e01') = 'draft', 'approved -> the job is draft';
  assert (select status from public.job_status_requests where id = current_setting('app.back_req')::uuid) = 'approved',
    'the request is approved';
  assert coalesce(current_setting('app.job_lifecycle', true), '') <> 'on', 'the lifecycle flag is off again';
end $$;

-- Rejected: the job stays open, the request is rejected, the requester hears why.
set app.test_uid = '00000000-0000-0000-0000-000000000005';
select set_config('app.back_req2',
  public.request_job_back('70000000-0000-0000-0000-000000000e02', 'ready', 'Wrong channels')::text, false);
set app.test_uid = '00000000-0000-0000-0000-000000000004';
do $$
declare v_req uuid := current_setting('app.back_req2')::uuid; v_res jsonb;
begin
  begin
    perform public.decide_approval((app.current_task('job_status', v_req)).id, 'rejected', '  ');
    raise exception 'FAIL: a rejection without a comment was accepted';
  exception when invalid_parameter_value then null;
  end;
  v_res := public.decide_approval((app.current_task('job_status', v_req)).id, 'changes_requested', 'Keep it live');
  assert v_res->>'subject_status' = 'rejected', format('changes requested counts as rejected: %s', v_res);
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000e02') = 'open', 'rejected -> the job stays open';
  assert (select status from public.job_status_requests where id = v_req) = 'rejected', 'the request is rejected';
  assert (app.current_task('job_status', v_req)).id is null, 'no step is left open';
end $$;
reset role;
do $$ begin
  assert exists (select 1 from public.notifications
                  where person_id = '20000000-0000-0000-0000-000000000005' and kind = 'job.back_returned'
                    and body = 'Keep it live' and link = '/hiring/jobs/70000000-0000-0000-0000-000000000e02'),
    'the requester is told why';
end $$;

-- A new ask is possible once the last one is decided.
set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
do $$ begin
  perform public.request_job_back('70000000-0000-0000-0000-000000000e02', 'draft', 'Second try');
  assert (select count(*) from public.job_status_requests
           where job_id = '70000000-0000-0000-0000-000000000e02' and status = 'pending') = 1, 'one pending again';
  -- the requester reads her own requests
  assert (select count(*) from public.job_status_requests where job_id = '70000000-0000-0000-0000-000000000e02') = 2,
    'jobs.view reads the requests';
end $$;

-- Omar, without jobs.view in B, reads none.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
do $$ begin
  assert (select count(*) from public.job_status_requests) = 0, 'no jobs.view, no requests';
end $$;

-- Resuming a hiring request puts its jobs back where they were (draft/ready included).
reset role;
set app.test_uid = '';
do $$
declare v_job uuid := '70000000-0000-0000-0000-000000000e04';
begin
  insert into public.jobs (id, company_id, title, status, hiring_request_id) values
    (v_job, '10000000-0000-0000-0000-00000000000b', 'Held job', 'ready', '60000000-0000-0000-0000-00000000000b');
  update public.jobs set status_before_hold = 'ready', status = 'on_hold' where id = v_job;
end $$;
select set_config('app.request_lifecycle', 'on', false);
update public.hiring_requests set status = 'on_hold', status_before_hold = 'approved'
 where id = '60000000-0000-0000-0000-00000000000b' and status <> 'on_hold';
select set_config('app.request_lifecycle', 'off', false);
set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
do $$ begin
  perform public.resume_hiring_request('60000000-0000-0000-0000-00000000000b');
  assert (select status from public.jobs where id = '70000000-0000-0000-0000-000000000e04') = 'ready',
    'resuming the request puts the held job back to ready';
end $$;

-- A job deleted while its ask waits: the ask goes with it and its step stops waiting.
reset role;
do $$
declare v_req uuid;
begin
  select id into v_req from public.job_status_requests
   where job_id = '70000000-0000-0000-0000-000000000e02' and status = 'pending';
  delete from public.jobs where id = '70000000-0000-0000-0000-000000000e02';
  assert not exists (select 1 from public.job_status_requests where id = v_req), 'the ask is gone with the job';
  assert (app.current_task('job_status', v_req)).id is null, 'no step is left waiting';
end $$;
rollback;
select 'job-back-approval: ok' as result;
