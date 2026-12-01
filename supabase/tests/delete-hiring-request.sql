-- Run after smoke.sql on the disposable local database only.
-- 0136 (30 Nov): only HR (jobs.edit) or an admin deletes a hiring request, and
-- only one that ended — cancelled or rejected. Requesters and approvers cannot.
begin;
reset role;
set app.test_uid = '';

-- Omar (grant ...04, Company A) only requests and approves hires; Fiona (grant ...02) is HR.
insert into public.grant_capabilities (grant_id, capability_key) values
  ('40000000-0000-0000-0000-000000000004', 'jobs.view'),
  ('40000000-0000-0000-0000-000000000004', 'jobs.request'),
  ('40000000-0000-0000-0000-000000000004', 'jobs.approve'),
  ('40000000-0000-0000-0000-000000000002', 'jobs.view'),
  ('40000000-0000-0000-0000-000000000002', 'jobs.edit')
on conflict do nothing;

-- Fixtures written straight in: the lifecycle triggers are not what is under test.
set session_replication_role = replica;
insert into public.hiring_requests (id, company_id, title, status, requested_by) values
  ('60000000-0000-0000-0000-000000000901', '10000000-0000-0000-0000-00000000000a', 'Del cancelled', 'cancelled', '20000000-0000-0000-0000-000000000003'),
  ('60000000-0000-0000-0000-000000000902', '10000000-0000-0000-0000-00000000000a', 'Del rejected',  'rejected',  '20000000-0000-0000-0000-000000000003'),
  ('60000000-0000-0000-0000-000000000903', '10000000-0000-0000-0000-00000000000a', 'Del pending',   'submitted', '20000000-0000-0000-0000-000000000003'),
  ('60000000-0000-0000-0000-000000000904', '10000000-0000-0000-0000-00000000000a', 'Del approved',  'approved',  '20000000-0000-0000-0000-000000000003'),
  ('60000000-0000-0000-0000-000000000905', '10000000-0000-0000-0000-00000000000b', 'Del other co',  'cancelled', '20000000-0000-0000-0000-000000000005');
set session_replication_role = origin;

create function pg_temp.deleted(p_id uuid) returns int language plpgsql as $$
declare n int;
begin
  delete from public.hiring_requests where id = p_id;
  get diagnostics n = row_count;
  return n;
end $$;

set role authenticated;

-- The requester (who is also an approver) cannot delete, not even their own cancelled request.
set app.test_uid = '00000000-0000-0000-0000-000000000003';
do $$ begin
  if pg_temp.deleted('60000000-0000-0000-0000-000000000901') <> 0 then
    raise exception 'FAIL: a requester/approver deleted a cancelled request';
  end if;
end $$;
-- …and still sees the request (the old `for all` policy also granted SELECT; smoke.sql covers updates).
do $$ begin
  if not exists (select 1 from public.hiring_requests where id = '60000000-0000-0000-0000-000000000901') then
    raise exception 'FAIL: the requester lost sight of the request';
  end if;
end $$;

-- HR deletes what ended, and nothing else.
set app.test_uid = '00000000-0000-0000-0000-000000000002';
do $$ begin
  if pg_temp.deleted('60000000-0000-0000-0000-000000000903') <> 0 then raise exception 'FAIL: HR deleted a pending request'; end if;
  if pg_temp.deleted('60000000-0000-0000-0000-000000000904') <> 0 then raise exception 'FAIL: HR deleted an approved request'; end if;
  if pg_temp.deleted('60000000-0000-0000-0000-000000000905') <> 0 then raise exception 'FAIL: HR deleted in another company'; end if;
  if pg_temp.deleted('60000000-0000-0000-0000-000000000901') <> 1 then raise exception 'FAIL: HR could not delete a cancelled request'; end if;
  if pg_temp.deleted('60000000-0000-0000-0000-000000000902') <> 1 then raise exception 'FAIL: HR could not delete a rejected request'; end if;
end $$;

-- An admin deletes a cancelled request anywhere.
set app.test_uid = '00000000-0000-0000-0000-000000000004';
do $$ begin
  if pg_temp.deleted('60000000-0000-0000-0000-000000000905') <> 1 then raise exception 'FAIL: an admin could not delete a cancelled request'; end if;
end $$;

rollback;
\echo 'delete-hiring-request: ok'
