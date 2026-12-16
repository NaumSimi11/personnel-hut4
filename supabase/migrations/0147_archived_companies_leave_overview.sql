-- 0147 — an archived company leaves the Overview (16 Dec).
--
-- archive_company (0026) refuses while anyone is employed, but the company's
-- jobs, requests, interviews and the like stay behind. Overview kept showing
-- them: the setup banner asked for an IT person in a company that is closed,
-- and the recruitment block counted its jobs. Both functions now skip a
-- company whose archived_at is set; the holding is never archived and stays.
-- dashboard_snapshot (0044) already reads only live companies (my_companies
-- and the payroll block); its kudos wall is between people, not companies.
-- Each body is the latest one (setup_gaps 0121, hiring_summary 0097) with
-- only that filter added.

begin;

-- ------------------------------------------------------------- setup_gaps
create or replace function public.setup_gaps() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_admin boolean := app.is_admin();
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'can_fix', v_admin,
    'companies', coalesce((
      select jsonb_agg(g order by g->>'company_name')
        from (
          select jsonb_build_object(
                   'company_id', c.id,
                   'company_name', c.name,
                   'missing_roles', to_jsonb(array_remove(array[
                     case when not app.has_live_owner(c.id, 'it_owner') then 'it_owner' end,
                     case when not app.has_live_owner(c.id, 'general_admin') then 'general_admin' end], null)),
                   'missing_inboxes', to_jsonb(array_remove(array[
                     case when nullif(btrim(coalesce(c.it_notification_email, '')), '') is null then 'it' end,
                     case when nullif(btrim(coalesce(c.hr_notification_email, '')), '') is null then 'hr' end], null))) as g
            from public.companies c
           where c.archived_at is null
             and (v_admin or app.has_capability(c.id, 'employment.edit'))
        ) x
       where jsonb_array_length(g->'missing_roles') > 0 or jsonb_array_length(g->'missing_inboxes') > 0), '[]'::jsonb));
end $$;

revoke all on function public.setup_gaps() from public, anon;
grant execute on function public.setup_gaps() to authenticated;

-- --------------------------------------------------------- hiring_summary
create or replace function public.hiring_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_visible uuid[];
  v_by_job jsonb;
  v_not_responding bigint;
  v_recent jsonb;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;

  select coalesce(array_agg(c.id), '{}') into v_visible
    from public.companies c
   where c.archived_at is null and app.has_capability(c.id, 'candidates.view');

  select coalesce(jsonb_agg(jsonb_build_object(
           'job_id', g.job_id, 'stage_key', g.stage_key, 'in_play', g.in_play,
           'count', g.n, 'last_received_at', g.last_received_at)
         order by g.job_id, g.stage_key, g.in_play desc), '[]'::jsonb) into v_by_job
    from (
      select a.job_id, a.stage_key, a.in_play, count(*) as n, max(a.received_at) as last_received_at
        from public.applications a
        join public.jobs j on j.id = a.job_id
       where a.company_id = any (v_visible)
         and j.status in ('ready', 'open', 'on_hold')
       group by a.job_id, a.stage_key, a.in_play
    ) g;

  select count(*) into v_not_responding
    from public.applications a
   where a.company_id = any (v_visible) and a.in_play and app.not_responding(a);

  select coalesce(jsonb_agg(jsonb_build_object(
           'application_id', r.id, 'candidate_name', r.candidate_name, 'job_title', r.job_title,
           'company_name', r.company_name, 'stage_key', r.stage_key, 'received_at', r.received_at)
         order by r.received_at desc, r.id), '[]'::jsonb) into v_recent
    from (
      select a.id, c.full_name as candidate_name, j.title as job_title, co.name as company_name,
             a.stage_key, a.received_at
        from public.applications a
        join public.candidates c on c.id = a.candidate_id
        join public.jobs j on j.id = a.job_id
        join public.companies co on co.id = a.company_id
       where a.company_id = any (v_visible) and a.in_play
         and j.status in ('ready', 'open', 'on_hold')
       order by a.received_at desc, a.id
       limit 5
    ) r;

  return jsonb_build_object('by_job', v_by_job, 'not_responding', v_not_responding, 'recent', v_recent);
end $$;

revoke all on function public.hiring_summary() from public, anon;
grant execute on function public.hiring_summary() to authenticated;

commit;
