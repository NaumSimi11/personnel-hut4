-- 0134: give one person the same access in several companies at once (26 Nov).
--
-- Access stays per company (a Recruiter at Hut4 does not see Synami's
-- candidates), but HR gives the secretary the same role everywhere. Until now
-- that was one save per company. apply_access_to_companies writes the same
-- role and permissions to every company passed, all or nothing:
--   * the caller needs "Manage access" in every one of them;
--   * each permission must exist and bring its prerequisites;
--   * the grant takes the role's name, and its permissions are replaced by the list;
--   * optionally (admins only, the General Administrator role only) the person
--     is also named the company's General Administrator, which hands them the
--     open equipment lines (0133).

begin;

create or replace function public.apply_access_to_companies(
  p_person_id uuid,
  p_preset_id uuid,
  p_capabilities text[],
  p_company_ids uuid[],
  p_name_general_admin boolean default false
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_caps text[] := coalesce((select array_agg(distinct c) from unnest(p_capabilities) c where c is not null), '{}');
  v_companies uuid[] := coalesce((select array_agg(distinct c) from unnest(p_company_ids) c where c is not null), '{}');
  v_company uuid;
  v_grant uuid;
  v_bad text;
  v_preset_name text;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.people where id = p_person_id and archived_at is null) then
    raise exception 'That person no longer exists.' using errcode = '22023';
  end if;
  if cardinality(v_companies) = 0 then
    raise exception 'Choose at least one company.' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(v_companies) c
              where not exists (select 1 from public.companies co where co.id = c and co.archived_at is null)) then
    raise exception 'One of the companies is archived or gone.' using errcode = '22023';
  end if;
  select string_agg(co.name, ', ' order by co.name) into v_bad
    from public.companies co
   where co.id = any (v_companies) and not app.has_capability(co.id, 'access.manage');
  if v_bad is not null then
    raise exception 'You need "Manage access" in %.', v_bad using errcode = '42501';
  end if;
  select string_agg(c, ', ') into v_bad
    from unnest(v_caps) c where not exists (select 1 from public.capabilities k where k.key = c);
  if v_bad is not null then
    raise exception 'Unknown permission: %.', v_bad using errcode = '22023';
  end if;
  select string_agg(d.capability_key || ' needs ' || d.requires_key, '; ') into v_bad
    from public.capability_dependencies d
   where d.capability_key = any (v_caps) and not d.requires_key = any (v_caps);
  if v_bad is not null then
    raise exception 'Missing prerequisite: %.', v_bad using errcode = '22023';
  end if;
  if p_preset_id is not null then
    select name into v_preset_name from public.permission_presets where id = p_preset_id and archived_at is null;
    if v_preset_name is null then
      raise exception 'That role is no longer offered.' using errcode = '22023';
    end if;
  end if;
  if p_name_general_admin then
    if not app.is_admin() then
      raise exception 'Only an admin names the General Administrator.' using errcode = '42501';
    end if;
    if v_preset_name is distinct from 'General Administrator' then
      raise exception 'Only someone given the General Administrator role can be named General Administrator.' using errcode = '22023';
    end if;
  end if;

  foreach v_company in array v_companies loop
    insert into public.access_grants (person_id, company_id, source_preset_id, granted_by)
      values (p_person_id, v_company, p_preset_id, app.current_person_id())
    on conflict (person_id, company_id) do update
      set source_preset_id = excluded.source_preset_id, granted_by = excluded.granted_by
    returning id into v_grant;
    delete from public.grant_capabilities where grant_id = v_grant and not capability_key = any (v_caps);
    insert into public.grant_capabilities (grant_id, capability_key)
      select v_grant, c from unnest(v_caps) c
       where not exists (select 1 from public.grant_capabilities g where g.grant_id = v_grant and g.capability_key = c);
    if p_name_general_admin then
      insert into public.workflow_owners (company_id, role_key, person_id)
        values (v_company, 'general_admin', p_person_id)
      on conflict (company_id, role_key) do update set person_id = excluded.person_id;
    end if;
  end loop;

  return jsonb_build_object('companies', cardinality(v_companies), 'permissions', cardinality(v_caps),
                            'named_general_admin', coalesce(p_name_general_admin, false));
end $$;

revoke all on function public.apply_access_to_companies(uuid, uuid, text[], uuid[], boolean) from public, anon;
grant execute on function public.apply_access_to_companies(uuid, uuid, text[], uuid[], boolean) to authenticated;

commit;
