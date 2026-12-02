-- 0144 — a candidate can be deleted with everything on them (2 Dec).
--
-- Delete refused a candidate with applications, notes or files ("Archive them
-- instead"), and HR had no way through. Now the page asks: archive, or
-- delete everything. Deleting everything is delete_candidate with p_force:
-- their applications (with interviews, offers and those offers' approval
-- steps, files, emails, history), their notes and files, then the candidate.
-- Someone who was hired stays on the record. Without p_force it refuses
-- exactly as before. The one-argument form is dropped: an overload makes the
-- call ambiguous from PostgREST (0043).

begin;

drop function if exists public.delete_candidate(uuid);

create or replace function public.delete_candidate(p_candidate_id uuid, p_force boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := app.current_person_id();
  v_cand record;
  v_apps uuid[];
  v_offers uuid[];
  v_notes int;
  v_files int;
  v_paths text[];
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_cand from public.candidates where id = p_candidate_id for update;
  if not found then
    raise exception 'That candidate no longer exists.' using errcode = '22023';
  end if;
  if not app.can_source_candidates() then
    raise exception 'Deleting a candidate needs "Work the talent pool".' using errcode = '42501';
  end if;

  select coalesce(array_agg(id), '{}') into v_apps from public.applications where candidate_id = p_candidate_id;
  select count(*) into v_notes from public.candidate_notes where candidate_id = p_candidate_id;
  select count(*) into v_files from public.candidate_files where candidate_id = p_candidate_id;

  if coalesce(p_force, false) then
    if exists (select 1 from public.applications where candidate_id = p_candidate_id
                and (stage_key = 'hired' or employment_period_id is not null)) then
      raise exception '% was hired, so they stay on the record. Archive them instead.', v_cand.full_name using errcode = '22023';
    end if;
    -- Each application's company must allow working candidates there.
    if exists (select 1 from public.applications a where a.candidate_id = p_candidate_id
                and not app.has_capability(a.company_id, 'candidates.review')) then
      raise exception 'Some of their applications are in a company where you cannot change candidates.' using errcode = '42501';
    end if;
  else
    if v_cand.do_not_contact then
      raise exception '% asked never to be contacted again. That has to be remembered, or they will be sourced afresh next week. Archive them instead.',
        v_cand.full_name using errcode = '22023';
    end if;
    if coalesce(array_length(v_apps, 1), 0) > 0 then
      raise exception '% has % on record. Archive them instead.', v_cand.full_name,
        case when array_length(v_apps, 1) = 1 then 'an application' else array_length(v_apps, 1) || ' applications' end
        using errcode = '22023';
    end if;
    if v_notes > 0 then
      raise exception 'There % on %. Archive them instead, so it is not lost.',
        case when v_notes = 1 then 'is a note' else 'are ' || v_notes || ' notes' end, v_cand.full_name using errcode = '22023';
    end if;
    if v_files > 0 then
      raise exception '% has % on file. Archive them instead.', v_cand.full_name,
        case when v_files = 1 then 'a document' else v_files || ' documents' end using errcode = '22023';
    end if;
  end if;

  -- Storage is out of SQL's reach; the paths go back so the app removes the files.
  select coalesce(array_agg(p), '{}') into v_paths from (
    select storage_path p from public.candidate_files where candidate_id = p_candidate_id
    union all
    select storage_path from public.application_files where application_id = any (v_apps)) f;
  select coalesce(array_agg(id), '{}') into v_offers from public.offers where application_id = any (v_apps);
  delete from public.approval_tasks where subject_type = 'offer' and subject_id = any (v_offers);
  delete from public.offers where id = any (v_offers);
  delete from public.applications where id = any (v_apps);
  -- Notes, files and emails cascade with the candidate.
  delete from public.candidates where id = p_candidate_id;
  return jsonb_build_object('deleted', true, 'name', v_cand.full_name,
    'applications', coalesce(array_length(v_apps, 1), 0), 'notes', v_notes, 'files', v_files,
    'storage_paths', to_jsonb(v_paths));
end $$;

revoke all on function public.delete_candidate(uuid, boolean) from public, anon;
grant execute on function public.delete_candidate(uuid, boolean) to authenticated;

commit;
