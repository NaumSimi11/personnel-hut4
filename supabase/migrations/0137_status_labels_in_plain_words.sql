-- 0137: statuses read in plain words.
--
-- 0098 seeded HR's statuses with the key as the label (sourced,
-- interview_to_schedule, rejected_after_interview, ...), so Set status and the
-- pipeline showed snake_case. This gives every status a label a person reads.
-- Keys do not change, so the Zoho import (0098) and existing applications are
-- unaffected. Only a label that still equals its key is touched: a status an
-- admin renamed on Hiring -> Labels keeps its name, and running this twice
-- changes nothing. "Withdrew" appears at three stages on purpose; Set status
-- shows one stage at a time.
--
-- set_application_status and remove_sub_status swap a stored reason for the
-- new status's label only while the reason still equals the OLD label
-- (applications.rejected_reason / withdrawn_reason). Those reasons were stored
-- as the raw key, so they are rewritten to the new label here; words somebody
-- typed are left alone. The rewrite is app.relabel_stored_reasons(), so it can
-- be tested and run again.

begin;

update public.application_sub_statuses s
   set label = v.label
  from (values
    ('applied',                  'Applied'),
    ('sourced',                  'Sourced'),
    ('contact',                  'To contact'),
    ('contacted',                'Contacted'),
    ('interested',               'Interested'),
    ('no_response',              'No response'),
    ('not_interested',           'Not interested'),
    ('unqualified',              'Unqualified'),
    ('contact_in_future',        'Contact in future'),
    ('do_not_contact',           'Do not contact'),
    ('withdrawn_screening',      'Withdrew'),
    ('interview_to_schedule',    'To schedule'),
    ('interview_hr',             'HR interview'),
    ('interview_stakeholders',   'Stakeholder interview'),
    ('interview_task',           'Task / test'),
    ('rejected_by_hr',           'Rejected by HR'),
    ('rejected_after_interview', 'Rejected after interview'),
    ('withdrawn',                'Withdrew'),
    ('offer_made',               'Offer made'),
    ('offer_declined',           'Offer declined'),
    ('withdrawn_offer',          'Withdrew'),
    ('hired',                    'Hired')
  ) v(key, label)
 where s.key = v.key
   and s.label = s.key;

create or replace function app.relabel_stored_reasons() returns int
language plpgsql security definer set search_path = public as $$
declare v_a int; v_b int;
begin
  perform set_config('app.bulk_import', 'on', true);   -- no audit row or notification per row
  update public.applications a
     set rejected_reason = s.label
    from public.application_sub_statuses s
   where s.key = a.sub_status_key and s.label <> s.key
     and lower(btrim(a.rejected_reason)) = lower(s.key) and a.rejected_reason <> s.label;
  get diagnostics v_a = row_count;
  update public.applications a
     set withdrawn_reason = s.label
    from public.application_sub_statuses s
   where s.key = a.sub_status_key and s.label <> s.key
     and lower(btrim(a.withdrawn_reason)) = lower(s.key) and a.withdrawn_reason <> s.label;
  get diagnostics v_b = row_count;
  perform set_config('app.bulk_import', 'off', true);
  return v_a + v_b;
end $$;
revoke all on function app.relabel_stored_reasons() from public;

select app.relabel_stored_reasons();

commit;
