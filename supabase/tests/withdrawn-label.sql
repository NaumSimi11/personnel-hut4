-- Run after the migrations on the disposable local database only.
-- 0146: the three withdrawn statuses read "Withdrawn", not "Withdrew".
do $$
declare v_bad text;
begin
  select string_agg(key || '=' || label, ', ') into v_bad from public.application_sub_statuses
   where key in ('withdrawn_screening', 'withdrawn', 'withdrawn_offer') and label <> 'Withdrawn';
  if v_bad is not null then
    raise exception 'FAIL: withdrawn statuses not labelled Withdrawn: %', v_bad;
  end if;
  if exists (select 1 from public.application_sub_statuses where label = 'Withdrew') then
    raise exception 'FAIL: a status is still labelled Withdrew';
  end if;
end $$;

-- The rewrite: an old "Withdrew" label and reason follow; an admin's rename and typed words stay.
begin;
reset role;
set app.test_uid = '';
update public.application_sub_statuses set label = 'Withdrew' where key = 'withdrawn_offer';
update public.application_sub_statuses set label = 'Left for another offer' where key = 'withdrawn_screening';
insert into public.jobs (id, company_id, title, status) values
  ('70000000-0000-0000-0000-000000000d11', '10000000-0000-0000-0000-00000000000b', 'Withdrawn label job', 'open');
insert into public.candidates (id, full_name) values
  ('80000000-0000-0000-0000-000000000d11', 'Withdrawn A'),
  ('80000000-0000-0000-0000-000000000d12', 'Withdrawn B'),
  ('80000000-0000-0000-0000-000000000d13', 'Withdrawn C');
insert into public.applications (id, job_id, company_id, candidate_id, stage_key, sub_status_key, withdrawn_reason) values
  ('90000000-0000-0000-0000-000000000d11', '70000000-0000-0000-0000-000000000d11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000d11', 'interview', 'withdrawn', 'Withdrew'),
  ('90000000-0000-0000-0000-000000000d12', '70000000-0000-0000-0000-000000000d11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000d12', 'interview', 'withdrawn', 'Moved abroad.'),
  ('90000000-0000-0000-0000-000000000d13', '70000000-0000-0000-0000-000000000d11', '10000000-0000-0000-0000-00000000000b',
   '80000000-0000-0000-0000-000000000d13', 'screening', 'withdrawn_screening', 'Withdrew');
do $$ begin
  assert app.relabel_withdrew() = 2, 'one label and one reason were rewritten';
  assert (select label from public.application_sub_statuses where key = 'withdrawn_offer') = 'Withdrawn',
    'a status still labelled Withdrew becomes Withdrawn';
  assert (select label from public.application_sub_statuses where key = 'withdrawn_screening') = 'Left for another offer',
    'an admin rename is kept';
  assert (select withdrawn_reason from public.applications where id = '90000000-0000-0000-0000-000000000d11') = 'Withdrawn',
    'a reason that was only the old label becomes Withdrawn';
  assert (select withdrawn_reason from public.applications where id = '90000000-0000-0000-0000-000000000d12') = 'Moved abroad.',
    'typed words are left alone';
  assert (select withdrawn_reason from public.applications where id = '90000000-0000-0000-0000-000000000d13') = 'Withdrew',
    'a status an admin renamed keeps its reason as it was';
  assert app.relabel_withdrew() = 0, 'running it again changes nothing';
end $$;
rollback;
select 'withdrawn-label: ok' as result;
