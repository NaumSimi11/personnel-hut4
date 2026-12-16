-- Run after the migrations on the disposable local database only.
-- 0137: statuses read in plain words; no live status is still labelled by its key.
do $$
declare v_n int; v_label text; v_keys text;
begin
  select count(*), string_agg(key, ', ') into v_n, v_keys from public.application_sub_statuses
   where label = key and archived_at is null;
  if v_n <> 0 then
    raise exception 'FAIL: % live statuses still have label = key: %', v_n, v_keys;
  end if;

  select label into v_label from public.application_sub_statuses where key = 'no_response';
  if v_label is distinct from 'No response' then
    raise exception 'FAIL: no_response is labelled %', v_label;
  end if;

  select label into v_label from public.application_sub_statuses where key = 'interview_task';
  if v_label is distinct from 'Task / test' then
    raise exception 'FAIL: interview_task is labelled %', v_label;
  end if;
end $$;

-- Stored reasons follow the labels (the rewrite, and the swap that depends on it).
begin;
reset role;
set app.test_uid = '';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000c11', '10000000-0000-0000-0000-00000000000b', 'Label test job', 'open');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000c11', 'Label A'),
  ('80000000-0000-0000-0000-000000000c12', 'Label B'),
  ('80000000-0000-0000-0000-000000000c13', 'Label C');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, rejected_reason, withdrawn_reason) values
  ('90000000-0000-0000-0000-000000000c11', '70000000-0000-0000-0000-000000000c11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000c11', 'interview', 'rejected_by_hr', 'rejected_by_hr', null),
  ('90000000-0000-0000-0000-000000000c12', '70000000-0000-0000-0000-000000000c11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000c12', 'interview', 'rejected_by_hr', 'Salary expectations far apart.', null),
  ('90000000-0000-0000-0000-000000000c13', '70000000-0000-0000-0000-000000000c11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000c13', 'interview', 'withdrawn', null, 'withdrawn');
do $$ begin
  assert app.relabel_stored_reasons() >= 2, 'the rewrite touched the raw-key reasons';
  assert (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-000000000c11') = 'Rejected by HR',
    'a reason equal to the key becomes the label';
  assert (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-000000000c12') = 'Salary expectations far apart.',
    'free text is left alone';
  assert (select withdrawn_reason from public.applications where id = '90000000-0000-0000-0000-000000000c13') = 'Withdrawn',
    'the withdrawn reason too (0146: Withdrawn)';
  assert app.relabel_stored_reasons() = 0, 'running it again changes nothing';
end $$;

-- A reason that is only the old status still follows the new one.
set role authenticated;
set app.test_uid = '00000000-0000-0000-0000-000000000005';
do $$ begin
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000c11']::uuid[], 'unqualified', '', 'skills');
  assert (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-000000000c11') = 'Unqualified',
    'a label-only reason follows the new status';
  perform public.set_application_status(array['90000000-0000-0000-0000-000000000c12']::uuid[], 'unqualified', '', 'skills');
  assert (select rejected_reason from public.applications where id = '90000000-0000-0000-0000-000000000c12') = 'Salary expectations far apart.',
    'a typed reason stays';
end $$;
rollback;
select 'status-labels: ok' as result;
