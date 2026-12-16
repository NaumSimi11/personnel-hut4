-- 0146: the withdrawn statuses read "Withdrawn", not "Withdrew".
--
-- 0137 labelled withdrawn_screening, withdrawn (interview) and withdrawn_offer
-- "Withdrew"; HR reads a status as a state, so it is "Withdrawn". Only a label
-- that is still exactly "Withdrew" changes: a status an admin renamed on
-- Hiring -> Labels keeps its name, and running this twice changes nothing.
--
-- As in 0137, set_application_status and remove_sub_status swap a stored
-- reason for the new status's label only while the reason still equals the
-- OLD label. Reasons that are just "Withdrew" on an application whose status
-- is now labelled "Withdrawn" are rewritten to match; words somebody typed are
-- left alone. The work is app.relabel_withdrew(), so it can be tested and run
-- again.

begin;

create or replace function app.relabel_withdrew() returns int
language plpgsql security definer set search_path = public as $$
declare v_a int; v_b int;
begin
  update public.application_sub_statuses
     set label = 'Withdrawn'
   where key in ('withdrawn_screening', 'withdrawn', 'withdrawn_offer')
     and label = 'Withdrew';
  get diagnostics v_a = row_count;

  perform set_config('app.bulk_import', 'on', true);   -- no audit row or notification per row
  update public.applications a
     set withdrawn_reason = s.label
    from public.application_sub_statuses s
   where s.key = a.sub_status_key
     and s.key in ('withdrawn_screening', 'withdrawn', 'withdrawn_offer')
     and s.label = 'Withdrawn'
     and btrim(a.withdrawn_reason) = 'Withdrew';
  get diagnostics v_b = row_count;
  perform set_config('app.bulk_import', 'off', true);
  return v_a + v_b;
end $$;
revoke all on function app.relabel_withdrew() from public;

select app.relabel_withdrew();

commit;
