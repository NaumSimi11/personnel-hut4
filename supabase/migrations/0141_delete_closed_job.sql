-- 0141 — a closed job can be deleted, its candidates' applications with it (2 Dec).
--
-- A job anybody applied to could not be deleted (applications.job_id is NO
-- ACTION), so a closed position stayed on the list for good. Now a closed job
-- goes in one step: its applications, their interviews, offers, files and
-- history, and the approval steps of those offers. The candidates stay in the
-- talent pool. A job someone was hired through stays as their record, and a
-- job still being worked is closed first.

begin;

create or replace function public.delete_closed_job(p_job_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_job public.jobs%rowtype;
  v_apps uuid[];
  v_offers uuid[];
  v_paths text[];
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_job from public.jobs where id = p_job_id for update;
  if not found then
    raise exception 'That job no longer exists.' using errcode = '22023';
  end if;
  if not (app.has_capability(v_job.company_id, 'jobs.edit') and app.has_capability(v_job.company_id, 'candidates.review')) then
    raise exception 'You cannot delete jobs and their candidates in this company.' using errcode = '42501';
  end if;
  if v_job.status <> 'closed' then
    raise exception 'Only a closed job can be deleted with its candidates. Close it first.' using errcode = '22023';
  end if;
  if exists (select 1 from public.applications where job_id = v_job.id and stage_key = 'hired') then
    raise exception 'Someone was hired through this job, so it stays as their record.' using errcode = '22023';
  end if;

  select coalesce(array_agg(id), '{}') into v_apps from public.applications where job_id = v_job.id;
  select coalesce(array_agg(id), '{}') into v_offers from public.offers where application_id = any (v_apps);
  -- Storage is out of SQL's reach; the paths go back so the app removes the files.
  select coalesce(array_agg(storage_path), '{}') into v_paths from public.application_files where application_id = any (v_apps);

  delete from public.approval_tasks where subject_type = 'offer' and subject_id = any (v_offers);
  delete from public.approval_tasks t using public.job_status_requests r
   where t.subject_type = 'job_status' and t.subject_id = r.id and r.job_id = v_job.id;
  delete from public.offers where id = any (v_offers);
  -- Interviews, scorecards, files, emails and events cascade with the application.
  delete from public.applications where id = any (v_apps);
  delete from public.jobs where id = v_job.id;

  return jsonb_build_object(
    'deleted', true,
    'applications', coalesce(array_length(v_apps, 1), 0),
    'offers', coalesce(array_length(v_offers, 1), 0),
    'storage_paths', to_jsonb(v_paths));
end $$;

revoke all on function public.delete_closed_job(uuid) from public, anon;
grant execute on function public.delete_closed_job(uuid) to authenticated;

commit;
