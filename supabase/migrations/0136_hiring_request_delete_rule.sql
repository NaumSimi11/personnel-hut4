-- 0136 — who deletes a hiring request (30 Nov).
--
-- Until now one `write` policy (for all) let anyone holding jobs.request,
-- jobs.edit or jobs.approve delete any request in the company — a requester
-- could delete someone else's pending request, and its history with it.
--
-- Now: insert and update keep the old rule; delete is HR's (jobs.edit, which
-- admins hold everywhere) and only for a request that ended — cancelled or
-- rejected. A request a job came from stays blocked by the jobs foreign key.

begin;

drop policy if exists write on public.hiring_requests;

-- A `for all` policy also granted SELECT: whoever may write a request sees it,
-- even without jobs.view. Kept as is — only deleting changes here.
create policy sel_writers on public.hiring_requests for select to authenticated
  using (app.has_capability(company_id, 'jobs.request')
         or app.has_capability(company_id, 'jobs.edit')
         or app.has_capability(company_id, 'jobs.approve'));

create policy ins on public.hiring_requests for insert to authenticated
  with check (app.has_capability(company_id, 'jobs.request')
              or app.has_capability(company_id, 'jobs.edit')
              or app.has_capability(company_id, 'jobs.approve'));

create policy upd on public.hiring_requests for update to authenticated
  using (app.has_capability(company_id, 'jobs.request')
         or app.has_capability(company_id, 'jobs.edit')
         or app.has_capability(company_id, 'jobs.approve'))
  with check (app.has_capability(company_id, 'jobs.request')
              or app.has_capability(company_id, 'jobs.edit')
              or app.has_capability(company_id, 'jobs.approve'));

create policy del on public.hiring_requests for delete to authenticated
  using (app.has_capability(company_id, 'jobs.edit')
         and status in ('cancelled', 'rejected'));

commit;
