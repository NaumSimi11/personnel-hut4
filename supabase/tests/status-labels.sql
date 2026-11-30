-- Run after the migrations on the disposable local database only.
-- 0137: statuses read in plain words; no live status is still labelled by its key.
do $$
declare v_n int; v_label text; v_keys text;
begin
  select count(*), string_agg(key, ', ') into v_n, v_keys from public.application_sub_statuses
   where label = key and archived_at is null;
  if v_n <> 0 then
    raise exception 'FAIL: % live statuses still have label = key: %', v_n, v_keys;
  end if;

  select label into v_label from public.application_sub_statuses where key = 'no_response';
  if v_label is distinct from 'No response' then
    raise exception 'FAIL: no_response is labelled %', v_label;
  end if;

  select label into v_label from public.application_sub_statuses where key = 'interview_task';
  if v_label is distinct from 'Task / test' then
    raise exception 'FAIL: interview_task is labelled %', v_label;
  end if;
end $$;
select 'status-labels: ok' as result;
