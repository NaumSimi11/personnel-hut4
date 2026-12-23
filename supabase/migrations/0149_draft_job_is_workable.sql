-- 0149 — a draft job is worked like a Ready one (HR, 16 Dec).
--
-- Candidates can be added to a job while it is still a draft, and working
-- them (status, notes, interviews, offer, hire) depends only on the
-- application being open. The one place the database still told a draft
-- apart: the last hire filled a Ready, Open or On hold job but left a draft
-- one sitting in Draft. Now it fills a draft too. Otherwise as 0097.

begin;

create or replace function app.applications_fill_job() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if current_setting('app.bulk_import', true) = 'on' then return new; end if;
  if new.stage_key = 'hired' and old.stage_key is distinct from 'hired' then
    update public.jobs j
       set status = 'filled'
     where j.id = new.job_id
       and j.status in ('draft', 'ready', 'open', 'on_hold')
       and (select count(*) from public.applications a
             where a.job_id = new.job_id and a.stage_key = 'hired') >= app.job_headcount(new.job_id);
    if found then
      perform app.close_in_play(new.job_id, app.current_person_id(), 'Position filled.');
    end if;
  end if;
  return new;
end $$;

commit;
