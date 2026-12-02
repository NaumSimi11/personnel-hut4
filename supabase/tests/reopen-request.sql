-- Run after smoke.sql on the disposable local database only.
-- 0142: a cancelled request that had been approved can be reopened; its jobs come back.
--   Ada (…04): platform admin. Omar (…03): no grants in B.
begin;
reset role;
set app.test_uid = '';
insert into public.hiring_requests (id, company_id, title, status, headcount) values
  ('b0000000-0000-0000-0000-0000000004a1', '10000000-0000-0000-0000-00000000000b', 'Reopen me', 'approved', 1),
  ('b0000000-0000-0000-0000-0000000004a2', '10000000-0000-0000-0000-00000000000b', 'Never approved', 'submitted', 1);
insert into public.jobs (id, company_id, title, status, hiring_request_id, opened_at) values
  ('70000000-0000-0000-0000-0000000004a1', '10000000-0000-0000-0000-00000000000b', 'Reopen me', 'open',
   'b0000000-0000-0000-0000-0000000004a1', now() - interval '3 days');

set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';
select public.cancel_hiring_request('b0000000-0000-0000-0000-0000000004a1', 'Budget frozen.');
select public.cancel_hiring_request('b0000000-0000-0000-0000-0000000004a2', 'Not needed.');

-- Only the requester or HR.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
do $$ begin
  begin
    perform public.reopen_hiring_request('b0000000-0000-0000-0000-0000000004a1');
    raise exception 'FAIL: reopened by someone who may not steer it';
  exception when insufficient_privilege then null;
  end;
end $$;
set app.test_uid = '00000000-0000-0000-0000-000000000004';

-- Never approved: submit a new one instead.
do $$ begin
  begin
    perform public.reopen_hiring_request('b0000000-0000-0000-0000-0000000004a2');
    raise exception 'FAIL: reopened a request that was never approved';
  exception when others then
    if sqlerrm <> 'This request was never approved, so it cannot be reopened. Request the hire again instead.' then raise; end if;
  end;
end $$;

-- Reopened: approved again, the reason cleared, the job open again, the history says so.
do $$
declare r jsonb; v record;
begin
  r := public.reopen_hiring_request('b0000000-0000-0000-0000-0000000004a1');
  select status, cancel_reason into v from public.hiring_requests where id = 'b0000000-0000-0000-0000-0000000004a1';
  if v.status <> 'approved' or v.cancel_reason is not null then
    raise exception 'FAIL: reopen left the request % (%)', v.status, v.cancel_reason;
  end if;
  select status, closed_at, closed_reason into v from public.jobs where id = '70000000-0000-0000-0000-0000000004a1';
  if v.status <> 'open' or v.closed_at is not null or v.closed_reason is not null then
    raise exception 'FAIL: the job stayed % (%)', v.status, v.closed_reason;
  end if;
  if (r->>'jobs_reopened')::int <> 1 then raise exception 'FAIL: reopen answered %', r; end if;
  if not exists (select 1 from public.hiring_request_history
                  where request_id = 'b0000000-0000-0000-0000-0000000004a1' and kind = 'reopened') then
    raise exception 'FAIL: the history does not say reopened';
  end if;
end $$;

-- Only a cancelled request reopens.
do $$ begin
  begin
    perform public.reopen_hiring_request('b0000000-0000-0000-0000-0000000004a1');
    raise exception 'FAIL: reopened an approved request';
  exception when others then
    if sqlerrm <> 'Only a cancelled request can be reopened.' then raise; end if;
  end;
end $$;
rollback;

\echo 'reopen-request: ok'
