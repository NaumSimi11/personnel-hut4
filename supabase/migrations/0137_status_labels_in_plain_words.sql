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

commit;
