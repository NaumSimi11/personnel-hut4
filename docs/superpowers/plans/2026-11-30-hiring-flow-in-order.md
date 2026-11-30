# Hiring Flow In Order — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A recruiter goes from approved request to hire on the job page, always moving forward, with exactly one obvious next button at each step.

**Architecture:** Keep the database flow (stages, `set_application_status`, interviews, offers) as it is. Put the rules in one new pure module, `lib/hiringFlow.ts`, covering tabs, the next action per candidate, the statuses per stage and the job status choices. Split `JobPage.vue` (1,220 lines) into a Setup tab and a Candidates tab built on that module. One data migration gives the statuses readable labels.

**Tech Stack:** Vue 3 `<script setup>` + TypeScript, Supabase (Postgres, RLS, RPC), Vitest (`npm test` in `app/`), Playwright (`npm run test:e2e` in `app/`).

**Spec:** `task.md` → "remove board from the tabs in the hiring…" → *Your walkthrough, 30 Nov*, *What the code does* and *Agreed workflow, 30 Nov*.

## Global Constraints

- Job tabs, in this order: `Overview · Setup · Candidates · Activity`. Board goes. Promotion moves into Setup.
- Candidates has stage views `Screening · Interview · Offer · Hired`, each with a count.
- One next button per candidate row, plus **Reject**. The labels are exactly: `Invite to interview`, `Schedule interview`, `Make offer`, `Confirm hire`.
- **Set status** offers only the statuses of the candidate's **current** stage. It never moves a candidate to another stage.
- Statuses show in plain words, never keys (`no_response` → `No response`).
- The job status follows the work: publishing a channel opens the job (already true, `JobChannelsPanel.vue:151-154`), and the last hire fills it (0090). By hand: **On hold**, **Closed** and **Reopen** (back to Open, from On hold, Closed or Filled). **Back to Draft** and **Back to Ready** take a reason and an approval (Task 7).
- The job page never *requires* leaving it to move a candidate on. The application page stays as the full record.
- Old links keep working: `?tab=board|applications|interviews` → Candidates, `?tab=description|channels|promotion` → Setup.
- Branch `feat/hiring-flow-in-order`, conventional commits, one PR. Migrations are tested locally first. Production gets exactly one migration, applied with psql on release (memory: *main deploys to production*).

## Decisions (maintainer, 30 Nov)

1. **Back to Draft or Ready needs approval.** A job past Ready can go back to Draft or Ready only through an approval. It goes to the same approvers as the hiring request (route kind `request`: "Hiring approver", `jobs.approve`, or the company's configured route), using the 0104 engine and showing in My approvals. On hold, Closed and Reopen stay direct.
2. **Admins can do every HR thing.** This already holds: `app.is_admin()` passes every capability check and approval step, and `auth.can()` passes admins in the UI. No new rights are needed. The full-process e2e runs as an admin, and Task 7 adds an SQL check that an admin can decide the new approval.
3. **The full hiring process gets a Playwright test.** It runs against a **local** Supabase stack in Docker. The live project would send real approval notifications to HR, and it's on the Free plan.
4. **"Make offer" waits for a held interview**, meaning an interview with `status = 'completed'` ("Mark completed" on the interview). It doesn't wait for a scorecard, because scorecards are blind (RLS hides colleagues' cards), so counting them would differ per viewer.
5. **Offer terms stay on the existing offer page** (`CandidateOfferPage.vue`) in this plan. **Make offer** moves the stage and opens that page, which gets a "Back to candidates" link to `?tab=candidates&stage=offer`. Bringing the terms inline is the next plan.
6. **Delete application** moves out of the row into a `More ▾` menu on the row. Nothing else holds it (the application page has no delete).
7. The statuses that close an application (`no_response`, `not_interested`, `contact_in_future`, `do_not_contact`, `withdrawn_*`, `offer_declined`) stay in **Set status** for their stage. Rejection statuses stay behind **Reject** (T9, unchanged).

## Review Focus

1. **A candidate in Interview with no interview row** (moved there before this change, e.g. test 3). The row must show **Schedule interview**, never **Make offer**. → Task 1 test `nextAction interview without held interview`.
2. **The schedule form is cancelled or fails after Invite to interview.** The candidate must stay visible under Interview with **Schedule interview**, not vanish or fall back to Screening. → Task 5 e2e `invite then cancel keeps candidate under Interview`.
3. **A status an admin retired that a candidate still carries.** The row shows "(retired)" and Set status still opens with the stage's live statuses. → Task 1 test `stageStatusOptions skips retired`.
4. **A bookmarked `?tab=board` or `?tab=interviews` link.** It lands on Candidates with no blank page. → Task 3 test `legacyTab maps old ids`.
5. **A job on hold or closed.** No **Invite to interview** or **Make offer** is offered (the database refuses moves on a closed job). → Task 1 test `nextAction on a job not open`.

---

### Task 0: Clear the ground

**Files:** none new.

- [ ] **Step 1:** The main checkout has unreleased work: `HiringRequestsPage.vue`, `hiringDelete.ts` and migration `0136`. Leave it alone. Build in a worktree off `main` instead: `git worktree add ../files-hiring-flow -b feat/hiring-flow-in-order main`. On release, 0136 must ship **before** 0137/0138, and Task 3's one-line change to `HiringRequestsPage.vue` gets merged with the 0136 edits.
- [ ] **Step 2:** `cd ../files-hiring-flow && (cd app && npm ci)`. Copy `.env.local` into the worktree (it's gitignored).
- [ ] **Step 3:** Baseline. Run `cd app && npm test && npm run typecheck`. Expected: all pass. Write the counts down.

### Task 1: The rules, in one pure module

**Files:**
- Create: `app/src/lib/hiringFlow.ts`
- Test: `app/src/lib/hiringFlow.test.ts`
- Modify: `app/src/lib/jobWorkspace.ts:33-44` (`currentStep`), `app/src/lib/jobWorkspace.test.ts`

**Interfaces — Produces:**
```ts
export type JobTabId = 'overview' | 'setup' | 'candidates' | 'activity'
export const JOB_TABS: readonly { id: JobTabId; label: string }[]
export function legacyTab(raw: string | undefined): JobTabId
export type NextAction = { kind: 'invite' | 'schedule' | 'offer' | 'confirm'; label: string } | null
export function nextAction(a: {
  stage_key: string; in_play: boolean; jobStatus: string
  interviews: { status: 'scheduled' | 'completed' | 'cancelled' }[]
  offerAccepted: boolean
}): NextAction
export function stageStatusOptions(rows: ReadonlyArray<SubStatusRow>, stageKey: string): { key: string; label: string }[]
export function manualJobStatusOptions(status: string): { to: 'open' | 'on_hold' | 'closed' | 'draft' | 'ready'; label: string; needsApproval: boolean }[]
```

- [ ] **Step 1: Write the failing tests** in `hiringFlow.test.ts`:
  - `JOB_TABS` labels equal `['Overview','Setup','Candidates','Activity']`.
  - `legacyTab maps old ids`: `board|applications|interviews → 'candidates'`, `description|channels|promotion → 'setup'`, `undefined|'nonsense' → 'overview'`, `'activity' → 'activity'`.
  - `nextAction`, with `jobStatus:'open'`: screening → `{kind:'invite',label:'Invite to interview'}`. Interview with `[]` or only `cancelled` → `schedule` / `Schedule interview`. Interview with `[scheduled]` → `null` (waiting for it to be held). Interview with any `completed` → `offer` / `Make offer`. Offer with `offerAccepted:false` → `null`, with `true` → `confirm` / `Confirm hire`. `hired` → `null`. `in_play:false` → `null`.
  - `nextAction on a job not open`: `jobStatus` `on_hold` or `closed` → `null` for every stage.
  - `nextAction interview without held interview`: `[scheduled, cancelled]` → `null`, never `offer`.
  - `stageStatusOptions`: for `'screening'`, it returns only screening rows, in `sort_order`, with no `outcome:'rejected'` row (`unqualified`) and no rows from other stages.
  - `stageStatusOptions skips retired`: a row with `archived_at` set is not offered.
  - `manualJobStatusOptions`: `open → [On hold, Closed, Back to Ready*, Back to Draft*]`, `on_hold → [Reopen(open), Closed, Back to Ready*, Back to Draft*]`, `closed|filled → [Reopen(open), Back to Ready*, Back to Draft*]`, `ready → [Back to Draft]` (direct, as today), `draft → []`. `*` = `needsApproval: true`; every other option is `false`.
  - In `jobWorkspace.test.ts`: `currentStep({status:'open', channels:[], applications:0, hired:0})` → `'publish'`.
- [ ] **Step 2:** `cd app && npx vitest run src/lib/hiringFlow.test.ts src/lib/jobWorkspace.test.ts`. Expected: FAIL (module missing, `'job'` ≠ `'publish'`).
- [ ] **Step 3:** Implement. `stageStatusOptions` builds on `pickableStatusGroups` from `stageStatuses.ts`. Don't re-sort. In `currentStep`, treat `open | on_hold | filled | closed` as at least `'publish'`.
- [ ] **Step 4:** Re-run. Expected: PASS. Then run `npm test`. Expected: the baseline count + the new tests, all green.
- [ ] **Step 5:** `git commit -m "feat: hiring flow rules in one module"`

### Task 2: Statuses in plain words (migration 0137)

**Files:**
- Create: `supabase/migrations/0137_status_labels_in_plain_words.sql`
- Create: `supabase/tests/status-labels.sql`

- [ ] **Step 1: Write the failing SQL test.** It asserts that `select count(*) from application_sub_statuses where label = key and archived_at is null` returns `0`, and that `label` for `no_response` is `No response`.
- [ ] **Step 2:** Run it against the local database (`supabase/tests/local-verify.sh` pattern). Expected: FAIL (22 rows have label = key).
- [ ] **Step 3: Write the migration.** `update … set label = v.label from (values …) v(key,label) where s.key = v.key and s.label = s.key`. It only touches labels nobody has renamed. Exact labels:
  `applied` Applied · `sourced` Sourced · `contact` To contact · `contacted` Contacted · `interested` Interested · `no_response` No response · `not_interested` Not interested · `unqualified` Unqualified · `contact_in_future` Contact in future · `do_not_contact` Do not contact · `withdrawn_screening` Withdrew · `interview_to_schedule` To schedule · `interview_hr` HR interview · `interview_stakeholders` Stakeholder interview · `interview_task` Task / test · `rejected_by_hr` Rejected by HR · `rejected_after_interview` Rejected after interview · `withdrawn` Withdrew · `offer_made` Offer made · `offer_declined` Offer declined · `withdrawn_offer` Withdrew · `hired` Hired.
  Keys don't change, so the Zoho import (0098) and existing applications are unaffected.
- [ ] **Step 4:** Apply locally and re-run the test. Expected: PASS.
- [ ] **Step 5:** `git commit -m "feat: statuses read in plain words"`

### Task 3: Requests → Prepare job is the obvious next step

**Files:**
- Modify: `app/src/pages/HiringRequestsPage.vue` (approved-row actions, ~`:511-525`)
- Test: `app/e2e/hiring-pipeline.spec.ts`

- [ ] **Step 1: Failing e2e assertion.** On an approved request row, the `Prepare job` button has class `button` and not `secondary`. After the job exists, the same applies to `Open job`.
- [ ] **Step 2:** Run `npx playwright test e2e/hiring-pipeline.spec.ts`. Expected: FAIL.
- [ ] **Step 3:** Drop `secondary` from those two buttons only.
- [ ] **Step 4:** Re-run. Expected: PASS.
- [ ] **Step 5:** `git commit -m "feat: prepare job stands out once a request is approved"`

### Task 4: Four tabs, with Setup as one checklist

**Files:**
- Create: `app/src/components/job/JobSetupTab.vue` (checklist: 1 Team → 2 Description → 3 Channels → 4 Promotion; each step shows ✓ when done)
- Create: `app/src/components/job/JobDescriptionEditor.vue` (moved out of `JobPage.vue:840-909`, with `saveDescription` and the criteria helpers)
- Modify: `app/src/pages/JobPage.vue`: `TABS` → `JOB_TABS`; the `?tab` read goes through `legacyTab`; remove the Board branch (`:922-930`) and the `JobPipelineBoard` import.
- Delete: `app/src/components/JobPipelineBoard.vue` (used only by JobPage; `lib/hiringBoard.ts` stays because Home uses it).
- Modify: Overview's Status card. Show `Status: <label>` as text, and the picker offers `manualJobStatusOptions(job.status)` (hidden when empty). "Next step" lines `:827-832` point at Setup / Candidates.
- Test: `app/e2e/job-workspace.spec.ts`

**Interfaces:** consumes `JOB_TABS`, `legacyTab` and `manualJobStatusOptions` from Task 1. `JobSetupTab` props are `{ job: Job; canEdit: boolean }` and it emits `changed`. `JobChannelsPanel` and `JobPromotionPanel` are reused unchanged.

- [ ] **Step 1: Failing e2e** in `job-workspace.spec.ts`:
  - The tab strip reads exactly `Overview Setup Candidates Activity`.
  - `?tab=board` shows Candidates.
  - Setup shows four numbered steps. After the description is saved, step 2 shows ✓.
  - On a draft job, Overview shows `Status: Draft` and no picker. After publishing a channel, it shows `Status: Open`, with the picker offering exactly `On hold`, `Closed`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement. `JobPage.vue` must end below 800 lines (`wc -l`).
- [ ] **Step 4:** Run the e2e, `npm run typecheck` and `npm test`. Expected: PASS.
- [ ] **Step 5:** `git commit -m "feat: job page in four tabs, setup as a checklist, board removed"`

### Task 5: Candidates by stage, one next button, scheduling in place

**Files:**
- Create: `app/src/components/job/JobCandidatesTab.vue` (stage views with counts, rows, toolbar Add / Upload CVs / Source from pool, moved from `JobPage.vue:931-1052`)
- Create: `app/src/components/ScheduleInterviewDialog.vue` (the schedule form moved out of `ApplicationInterviewsCard.vue`, ~`:67-160`; the card then uses this dialog too)
- Modify: `app/src/components/StatusDialog.vue`. New required prop `stageKey: string`; options come from `stageStatusOptions`. Remove the "moves the application to its stage" hint.
- Modify: `app/src/pages/CandidateOfferPage.vue`. Add a "← Back to candidates" link to `/hiring/jobs/:jobId?tab=candidates&stage=offer`.
- Test: `app/e2e/outreach.spec.ts`, plus a new `app/e2e/hiring-flow.spec.ts`

**Interfaces:**
- Consumes `nextAction` and `stageStatusOptions` (Task 1), `setApplicationStatus` and `firstOpenStatus` (existing).
- The `ScheduleInterviewDialog` props are `{ applicationId: string; companyId: string }`, and it emits `scheduled` and `cancel`.
- `JobCandidatesTab` reads `?stage=` (default `screening`) and loads each in-play application's `interviews(status)` and accepted offer in the same query as the rows.
- Row actions:
  - `invite` → `setApplicationStatus([id], firstOpenStatus(rows,'interview').key)`, then open `ScheduleInterviewDialog`.
  - `schedule` → open the dialog.
  - `offer` → move to `offer`, then route to the offer page.
  - `confirm` → existing `openConfirmHire`.
  - The row expands to show `ApplicationInterviewsCard` (mark completed, score) in place.
  - `More ▾` holds Set status and Delete application.

- [ ] **Step 1: Failing e2e**, `hiring-flow.spec.ts`. It walks one candidate and never leaves the job page except for offer terms:
  - Add a candidate → Screening shows `Invite to interview` + `Reject`.
  - Set status lists only screening labels (`Contacted` present, `To schedule` absent).
  - Invite → the dialog opens → schedule → the candidate is under Interview with no next button and the interview listed.
  - Expand → Mark completed → `Make offer` appears.
  - Make offer → the offer page → back link → Offer view.
  - `invite then cancel keeps candidate under Interview`: cancel the dialog, and the row is under Interview with `Schedule interview`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement. Update `outreach.spec.ts` selectors for the moved Set status.
- [ ] **Step 4:** Run `npm run test:e2e` (full, local only; E2E refuses production), `npm test` and `npm run typecheck`. Expected: all PASS, with the counts compared to the Task 0 baseline.
- [ ] **Step 5:** `git commit -m "feat: candidates by stage with one next step and scheduling in place"`

### Task 7: Back to Draft / Ready through an approval (migration 0138)

**Files:**
- Create: `supabase/migrations/0138_job_back_needs_approval.sql`
- Create: `supabase/tests/job-back-approval.sql`
- Create: `app/src/components/job/JobBackDialog.vue` (asks for the reason)
- Modify: the Overview Status card (Task 4). An option with `needsApproval` opens `JobBackDialog`. While a request is pending, the card shows `Waiting for approval: back to <Draft|Ready>`.
- Modify: `app/src/components/MyApprovalsPanel.vue`, so the new subject reads "Job back to Draft: <title> · <reason>".

**Interfaces — Produces:**
- Table `public.job_status_requests(id, job_id, company_id, to_status check in ('draft','ready'), reason text not null, requested_by, status check in ('pending','approved','rejected') default 'pending', created_at)`, with RLS select = `jobs.view` in the company.
- RPC `public.request_job_back(p_job_id uuid, p_to text, p_reason text) returns uuid`. It needs `jobs.edit`. It refuses if the job is `draft`/`ready`, if the reason is blank or over 2,000 characters, or if one is already pending. It calls `app.start_approval('job_status', id, company, 'request')`.
- `approval_tasks.subject_type` check gains `'job_status'`. `app.decide_task` (redefine from its **latest** version, in 0135 or later, and diff against it) gains the branch: approved → `jobs.status = to_status` under `app.job_lifecycle = 'on'`. Changes requested or rejected → request `rejected`, and the requester is notified with the comment. `app.task_subject_title` and `my_approvals().detail` get the new kind.
- A trigger on `jobs` (`before update of status`) refuses `open|on_hold|filled|closed → draft|ready` unless `app.job_lifecycle = 'on'`, with the message `Moving a job back to Draft or Ready needs approval.`

- [ ] **Step 1: Failing SQL test**, `job-back-approval.sql`, in `local-verify.sh` style:
  - A direct `update jobs set status='draft'` on an open job raises the message above.
  - `request_job_back` then `decide_approval(...,'approved')` → job `draft`.
  - Rejected → the job stays `open` and the request is `rejected`.
  - A second pending request is refused.
  - **As an admin** (claims of a platform admin), `decide_approval` succeeds.
  - As a person without `jobs.approve`, it raises `42501`.
- [ ] **Step 2:** `./supabase/tests/local-verify.sh`. Expected: the new test FAILS.
- [ ] **Step 3:** Write the migration. Re-run the full `local-verify.sh`. Expected: everything PASSES, older approval tests included.
- [ ] **Step 4:** UI. Add an e2e case in `job-workspace.spec.ts`: pick `Back to Draft` → reason → the card shows `Waiting for approval: back to Draft`. Run `npm test` and `npm run typecheck`.
- [ ] **Step 5:** `git commit -m "feat: a job goes back to draft or ready only with approval"`

### Task 8: The whole hiring process in Playwright, on a local stack

**Files:**
- Create: `supabase/config.toml` (`npx supabase init`, ports left at their defaults)
- Create: `scripts/e2e-local.sh`. It runs `npx supabase start`, applies `supabase/migrations/*` in order, seeds, builds the app against the local URL and keys, runs `playwright test e2e/hiring-full-process.spec.ts`, then `npx supabase stop`.
- Create: `supabase/tests/seed-e2e.sql` with one company, an admin person and auth user, a Hiring Manager person, a Recruiter and pipeline defaults. It's data only, with no copies of production rows.
- Modify: `app/playwright.config.ts`. `E2E_TARGET=local` reads `.env.e2e-local` (written by the script) and skips the production guard. Without it, behaviour is unchanged.
- Create: `app/e2e/hiring-full-process.spec.ts`

- [ ] **Step 1: Write the spec.** One `test.describe.serial`, signed in as the seeded admin. Each step asserts the single highlighted next button before clicking it:
  1. Request a hire (all fields) with the seeded HM → `Approve` → the row shows `Prepare job` as primary.
  2. Prepare job → Setup checklist: add a team member, write and save the description (✓), publish the internal channel → Overview shows `Status: Open` and step `03 Published`.
  3. Candidates → Add candidate → Screening row shows `Invite to interview`. Set status lists `Contacted` and not `To schedule`. Set `Contacted`.
  4. Invite to interview → schedule (tomorrow 10:00, 60 min) → Interview view, interview listed, no next button → expand → Mark completed → `Make offer`.
  5. Make offer → the offer page: terms → submit for approval → approve in My approvals → send → open the `/offer/:token` link → accept → Back to candidates → Offer view shows `Confirm hire`.
  6. Confirm hire → Hired view → the job shows `Filled` when headcount is 1 → the onboarding plan exists (step `06 Onboarding`).
  7. Back to Draft on a second, open job → approve → `Status: Draft`.
- [ ] **Step 2:** Run `./scripts/e2e-local.sh`. Expected: the spec FAILS only where Tasks 1–7 aren't done yet (run it after Task 7, so expect PASS).
- [ ] **Step 3:** Fix whatever the walk exposes, in the task that owns that code.
- [ ] **Step 4:** Run it twice in a row. Expected: green both times. Each run starts from a fresh `supabase start`.
- [ ] **Step 5:** `git commit -m "test: the whole hiring process end to end on a local stack"`

### Task 9: Prove it as a signed-in user, then release

- [ ] **Step 1:** Run locally and sign in as a recruiter (not the service key; memory: *verify as a signed-in user*). Walk request → hire for one candidate and time each tab: each must stay under 8 s.
- [ ] **Step 2:** Update `task.md`: mark the 30 Nov note done, with commit hashes. Add the offer-terms-inline follow-up to **Left**.
- [ ] **Step 3:** Run `/team-workflow:review` on the branch. Fix critical and high findings.
- [ ] **Step 4:** Open the PR. Release (migrate 0137 via psql, merge, push) only on the maintainer's go.
