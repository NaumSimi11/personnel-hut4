-- 0145_did_not_start_is_closed.sql
-- A hire who did not start (mark_did_not_start, 0108/0128) is a closed
-- record, like a former one: its end date is the planned start, not a
-- departure. Each function below is the latest definition unchanged except
-- for one guard:
--   * complete_departure (0010): only an active period that has started can
--     become former — not did-not-start, pre-start or a future start.
--   * cancel_departure (0040), schedule_employment_change (0018),
--     transfer_employment (0026): refuse a did-not-start period; the way to
--     fix it is Correct.

begin;

-- ------------------------------------------------------- complete_departure
create or replace function public.complete_departure(
  p_employment_period_id uuid
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_period record;
  v_plan_id uuid;
  v_open int := 0;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;

  select * into v_period from public.employment_periods
    where id = p_employment_period_id for update;
  if not found then
    raise exception 'Employment period not found.';
  end if;
  if not app.has_capability(v_period.company_id, 'departure.start') then
    raise exception 'Completing a departure requires departure.start in this company.'
      using errcode = '42501';
  end if;
  if v_period.status <> 'active' or v_period.start_date > current_date then
    raise exception 'Only someone who has started can be marked as former.' using errcode = '22023';
  end if;
  if v_period.end_date is null then
    raise exception 'Schedule the departure first: there is no employment end date.';
  end if;

  update public.employment_periods
    set status = 'former'
    where id = p_employment_period_id;

  select id into v_plan_id from public.plans
    where employment_period_id = p_employment_period_id
      and kind = 'offboarding' and status = 'in_progress'
    limit 1;
  if v_plan_id is not null then
    select count(*) into v_open from public.plan_tasks
      where plan_id = v_plan_id and status not in ('done','skipped');
    update public.plans
      set status = 'completed', completed_at = now()
      where id = v_plan_id;
  end if;

  return jsonb_build_object('plan_id', v_plan_id, 'open_tasks', v_open);
end $$;

revoke all on function public.complete_departure(uuid) from public, anon;
grant execute on function public.complete_departure(uuid) to authenticated, service_role;

-- --------------------------------------------------------- cancel_departure
create or replace function public.cancel_departure(p_employment_period_id uuid, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_period record;
  v_plan_id uuid;
begin
  if app.current_person_id() is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_period from public.employment_periods where id = p_employment_period_id for update;
  if not found then
    raise exception 'Employment period not found.' using errcode = 'P0002';
  end if;
  if not app.has_capability(v_period.company_id, 'departure.start') then
    raise exception 'Cancelling a departure requires departure.start in this company.' using errcode = '42501';
  end if;
  if v_period.status = 'former' then
    raise exception 'This employment has already ended; rehire instead.' using errcode = '22023';
  end if;
  if v_period.status = 'did_not_start' then
    raise exception 'This person did not start — correct the record instead.' using errcode = '22023';
  end if;
  if v_period.end_date is null then
    raise exception 'No departure is scheduled.' using errcode = '22023';
  end if;
  if v_period.transferred_to_period_id is not null then
    raise exception 'This departure is a transfer; cancel the transfer instead.' using errcode = '22023';
  end if;
  update public.employment_periods
     set end_date = null, last_working_date = null
   where id = p_employment_period_id;
  select id into v_plan_id from public.plans
    where employment_period_id = p_employment_period_id and kind = 'offboarding' and status = 'in_progress'
    limit 1;
  if v_plan_id is not null then
    update public.plans
       set status = 'cancelled', cancelled_reason = nullif(btrim(p_reason), ''), completed_at = now()
     where id = v_plan_id;
  end if;
  return jsonb_build_object('plan_id', v_plan_id, 'status', 'employed');
end $$;

revoke all on function public.cancel_departure(uuid, text) from public, anon;
grant execute on function public.cancel_departure(uuid, text) to authenticated, service_role;

-- ----------------------------------------------- schedule_employment_change
create or replace function public.schedule_employment_change(
  p_period_id uuid,
  p_effective_date date,
  p_changes jsonb,
  p_reason text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := app.current_person_id();
  v_period public.employment_periods;
  v_change_id uuid;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_period from public.employment_periods where id = p_period_id for update;
  if not found then
    raise exception 'Employment period not found.';
  end if;
  if not app.has_capability(v_period.company_id, 'employment.edit') then
    raise exception 'Changing employment requires employment.edit in this company.' using errcode = '42501';
  end if;
  if v_period.status = 'former' then
    raise exception 'This employment has ended; add a new period instead.';
  end if;
  if v_period.status = 'did_not_start' then
    raise exception 'This person did not start — correct the record instead.';
  end if;
  if p_effective_date is null then
    raise exception 'Choose the effective date.';
  end if;
  if p_effective_date < v_period.start_date then
    raise exception 'The effective date cannot be before the employment started.';
  end if;
  if v_period.end_date is not null and p_effective_date > v_period.end_date then
    raise exception 'The effective date is after the employment ends.';
  end if;
  perform app.validate_employment_change(v_period, p_changes);

  insert into public.employment_changes
      (employment_period_id, company_id, effective_date, changes, reason, created_by)
    values (p_period_id, v_period.company_id, p_effective_date, p_changes, nullif(trim(coalesce(p_reason, '')), ''), v_me)
    returning id into v_change_id;

  if p_effective_date <= current_date then
    if not app.apply_employment_change(v_change_id) then
      raise exception '%', coalesce((select failure_reason from public.employment_changes where id = v_change_id), 'The change could not be applied.');
    end if;
    return jsonb_build_object('change_id', v_change_id, 'applied', true);
  end if;
  return jsonb_build_object('change_id', v_change_id, 'applied', false);
end $$;

revoke all on function public.schedule_employment_change(uuid, date, jsonb, text) from public, anon;
grant execute on function public.schedule_employment_change(uuid, date, jsonb, text) to authenticated, service_role;

-- ------------------------------------------------------ transfer_employment
create or replace function public.transfer_employment(
  p_period_id uuid,
  p_company_id uuid,
  p_effective_date date,
  p_job_title text default null,
  p_employment_type_key text default null,
  p_reason text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := app.current_person_id();
  v_period public.employment_periods;
  v_target record;
  v_new uuid;
  v_title text;
  v_type text;
  v_now boolean;
begin
  if v_me is null then
    raise exception 'Sign in to continue.' using errcode = '42501';
  end if;
  select * into v_period from public.employment_periods where id = p_period_id for update;
  if not found then
    raise exception 'Employment period not found.';
  end if;
  if not app.has_capability(v_period.company_id, 'employment.edit') then
    raise exception 'Transferring needs employment.edit in the current company.' using errcode = '42501';
  end if;
  select * into v_target from public.companies where id = p_company_id;
  if not found or v_target.archived_at is not null then
    raise exception 'The target company is not available.';
  end if;
  if not app.has_capability(p_company_id, 'employment.edit') then
    raise exception 'Transferring needs employment.edit in the target company.' using errcode = '42501';
  end if;
  if p_company_id = v_period.company_id then
    raise exception 'That is the company the person already works for; schedule a change instead.';
  end if;
  if v_period.status = 'former' then
    raise exception 'This employment has ended; add a new period instead.';
  end if;
  if v_period.status = 'did_not_start' then
    raise exception 'This person did not start — correct the record instead.';
  end if;
  if v_period.transferred_to_period_id is not null then
    raise exception 'A transfer is already scheduled for this employment.';
  end if;
  if p_effective_date is null then
    raise exception 'Choose the transfer date.';
  end if;
  if p_effective_date <= v_period.start_date then
    raise exception 'The transfer date must be after the employment started (%).', v_period.start_date;
  end if;
  -- A scheduled departure has its own plan, dates and reason; a transfer must
  -- not silently overwrite them.
  if v_period.end_date is not null then
    raise exception 'A departure is already scheduled for this employment (ending %); it cannot also be transferred.', v_period.end_date;
  end if;
  v_now := p_effective_date <= current_date;

  -- Changes due before the move still belong to the old employment: apply
  -- them first, so closing it cancels only what was dated on or after, and
  -- the new period carries what the old one had become.
  perform app.apply_employment_change(c.id)
    from public.employment_changes c
    where c.employment_period_id = p_period_id and c.status = 'scheduled' and c.effective_date < p_effective_date;
  select * into v_period from public.employment_periods where id = p_period_id;
  v_title := coalesce(nullif(trim(coalesce(p_job_title, '')), ''), v_period.job_title);
  v_type := coalesce(nullif(trim(coalesce(p_employment_type_key, '')), ''), v_period.employment_type_key);
  if v_type is not null and not exists (select 1 from public.employment_types where key = v_type and archived_at is null) then
    raise exception 'Employment type not found.';
  end if;

  -- The old period closes the day before: dates first (so the exclusion
  -- constraint accepts the new range), status when the day has come.
  update public.employment_periods
    set end_date = p_effective_date - 1, last_working_date = p_effective_date - 1
    where id = p_period_id;
  insert into public.employment_periods
      (person_id, company_id, job_title, employment_type_key, status, start_date)
    values (v_period.person_id, p_company_id, v_title, v_type,
            case when v_now then 'active' else 'pre_start' end, p_effective_date)
    returning id into v_new;
  update public.employment_periods set transferred_to_period_id = v_new where id = p_period_id;
  if v_now then
    update public.employment_periods set status = 'former' where id = p_period_id;
  end if;
  -- What was scheduled for the old period cannot apply after the move.
  update public.employment_changes
    set status = 'cancelled', reason = concat_ws(' — ', reason, 'Cancelled by transfer')
    where employment_period_id = p_period_id and status = 'scheduled' and effective_date >= p_effective_date;
  if nullif(trim(coalesce(p_reason, '')), '') is not null then
    insert into public.employment_changes
        (employment_period_id, company_id, effective_date, changes, reason, created_by, status, applied_at)
      values (v_new, p_company_id, p_effective_date,
              jsonb_build_object('transfer_from', v_period.company_id), trim(p_reason), v_me, 'applied', now());
  end if;
  return jsonb_build_object('new_period_id', v_new, 'applied', v_now);
end $$;

revoke all on function public.transfer_employment(uuid, uuid, date, text, text, text) from public, anon;
grant execute on function public.transfer_employment(uuid, uuid, date, text, text, text) to authenticated, service_role;

commit;
