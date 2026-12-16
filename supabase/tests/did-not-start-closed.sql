-- Run after smoke.sql on the disposable local database only.
-- 0145: a hire who did not start is a closed record. Mark as former, cancel
-- departure, schedule change and transfer refuse it; Mark as former also
-- refuses anyone who has not started yet.
--   Ada (…04): platform admin.
begin;
reset role;
set app.test_uid = '';
insert into public.people (id, full_name) values
  ('20000000-0000-0000-0000-0000000145a1', 'Nora Noshow'),
  ('20000000-0000-0000-0000-0000000145a2', 'Finn Future'),
  ('20000000-0000-0000-0000-0000000145a3', 'Pippa Prestart'),
  ('20000000-0000-0000-0000-0000000145a4', 'Lars Leaving');
insert into public.employment_periods (id, person_id, company_id, job_title, status, start_date, end_date, last_working_date) values
  ('30000000-0000-0000-0000-0000000145a1', '20000000-0000-0000-0000-0000000145a1', '10000000-0000-0000-0000-00000000000b',
   'Analyst', 'did_not_start', current_date - 3, current_date - 3, current_date - 3),
  ('30000000-0000-0000-0000-0000000145a2', '20000000-0000-0000-0000-0000000145a2', '10000000-0000-0000-0000-00000000000b',
   'Analyst', 'active', current_date + 10, current_date + 40, current_date + 40),
  ('30000000-0000-0000-0000-0000000145a3', '20000000-0000-0000-0000-0000000145a3', '10000000-0000-0000-0000-00000000000b',
   'Analyst', 'pre_start', current_date - 1, current_date + 30, current_date + 30),
  ('30000000-0000-0000-0000-0000000145a4', '20000000-0000-0000-0000-0000000145a4', '10000000-0000-0000-0000-00000000000b',
   'Analyst', 'active', current_date - 100, current_date + 5, current_date + 5);

set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000004';

-- Did not start cannot be turned into former.
do $$ begin
  begin
    perform public.complete_departure('30000000-0000-0000-0000-0000000145a1');
    raise exception 'FAIL: did not start became former';
  exception when others then
    if sqlerrm <> 'Only someone who has started can be marked as former.' then raise; end if;
  end;
end $$;

-- Nor can someone who has not started yet, active or pre-start.
do $$ begin
  begin
    perform public.complete_departure('30000000-0000-0000-0000-0000000145a2');
    raise exception 'FAIL: a future starter became former';
  exception when others then
    if sqlerrm <> 'Only someone who has started can be marked as former.' then raise; end if;
  end;
  begin
    perform public.complete_departure('30000000-0000-0000-0000-0000000145a3');
    raise exception 'FAIL: a pre-start hire became former';
  exception when others then
    if sqlerrm <> 'Only someone who has started can be marked as former.' then raise; end if;
  end;
end $$;

-- Cancel departure would leave a did-not-start row with no end date.
do $$ begin
  begin
    perform public.cancel_departure('30000000-0000-0000-0000-0000000145a1', null);
    raise exception 'FAIL: cancelled the end of a did-not-start record';
  exception when others then
    if sqlerrm <> 'This person did not start — correct the record instead.' then raise; end if;
  end;
end $$;

-- No dated changes and no transfer on a record of someone who never started.
do $$ begin
  begin
    perform public.schedule_employment_change('30000000-0000-0000-0000-0000000145a1', current_date - 3,
      '{"job_title": "Senior Analyst"}'::jsonb, null);
    raise exception 'FAIL: scheduled a change on a did-not-start record';
  exception when others then
    if sqlerrm <> 'This person did not start — correct the record instead.' then raise; end if;
  end;
  begin
    perform public.transfer_employment('30000000-0000-0000-0000-0000000145a1', '10000000-0000-0000-0000-00000000000a',
      current_date + 5, null, null, null);
    raise exception 'FAIL: transferred a did-not-start record';
  exception when others then
    if sqlerrm <> 'This person did not start — correct the record instead.' then raise; end if;
  end;
end $$;

do $$ begin
  if (select status from public.employment_periods where id = '30000000-0000-0000-0000-0000000145a1') <> 'did_not_start'
     or (select end_date from public.employment_periods where id = '30000000-0000-0000-0000-0000000145a1') is null then
    raise exception 'FAIL: the did-not-start record changed';
  end if;
end $$;

-- Someone who started and is leaving still becomes former.
do $$
declare r jsonb;
begin
  r := public.complete_departure('30000000-0000-0000-0000-0000000145a4');
  if (select status from public.employment_periods where id = '30000000-0000-0000-0000-0000000145a4') <> 'former' then
    raise exception 'FAIL: a leaver was not marked former (%)', r;
  end if;
end $$;

-- A pre-start hire with a scheduled end can still have it cancelled.
do $$ begin
  perform public.cancel_departure('30000000-0000-0000-0000-0000000145a3', null);
  if (select end_date from public.employment_periods where id = '30000000-0000-0000-0000-0000000145a3') is not null then
    raise exception 'FAIL: the pre-start departure was not cancelled';
  end if;
end $$;
rollback;

\echo 'did-not-start-closed: ok'
