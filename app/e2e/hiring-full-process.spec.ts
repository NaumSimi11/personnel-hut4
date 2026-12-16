import { createClient } from '@supabase/supabase-js'
import { expect, test, type Locator, type Page } from '@playwright/test'

/**
 * The whole hiring process, in order (plan 2026-11-30, Task 8), signed in as
 * the seeded admin on a LOCAL stack (./scripts/e2e-local.sh):
 *
 *   1. request a hire with every field, the seeded Hiring Manager named → approve;
 *   2. prepare the job → Setup: team member, description, careers channel → Open;
 *   3. add a candidate → Screening, Set status lists Contacted not To schedule;
 *   4. invite → schedule → Interview, held → Make offer;
 *   5. offer terms → approval in My approvals → extended → the candidate accepts
 *      on /offer/:token → Confirm hire is next;
 *   6. confirm hire → Hired, the job Filled, the onboarding plan at 06 Onboarding;
 *   7. a second, open job goes back to Draft once the seeded hiring approver
 *      agrees (the admin asked, and whoever asks may not decide).
 *
 * Each step checks the one highlighted next button before clicking it. The
 * candidate's offer link is emailed in production; email is off locally, so
 * the token is read from the local database with the service key.
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''
// Seeded by scripts/e2e-local-seed.mjs + supabase/tests/seed-e2e.sql, with the same local password.
const APPROVER_EMAIL = 'e2e-approver@peopleos.test'
const LOCAL_URL = /^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?(\/|$)/

const TITLE = 'E2E Full Process Role'
const BACK_TITLE = 'E2E Full Process Back Role'
const HIRING_MANAGER = 'E2E Hiring Manager'
const TEAM_MEMBER = 'E2E Recruiter'
const CANDIDATE_NAME = 'E2E Full Process Candidate'
const CANDIDATE_EMAIL = 'e2e-full-process-candidate@example.test'

function serviceClient() {
  const url = process.env.SUPABASE_URL ?? ''
  const key = process.env.SUPABASE_SECRET_KEY ?? ''
  if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SECRET_KEY missing')
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })
}

/** A delete whose failure is logged, not swallowed (PostgREST reports FK failures in the response). */
async function drop(label: string, run: PromiseLike<{ error: { message: string } | null }>): Promise<void> {
  const { error } = await run
  if (error) console.warn(`[cleanup] ${label}: ${error.message}`)
}

const ids = (rows: { id: string }[] | null): string[] => (rows ?? []).map((r) => r.id)

/** What the hire leaves on the new person: plan, tasks, handovers, IT requests, then the person. */
async function cleanupHiredPerson(): Promise<void> {
  const db = serviceClient()
  const { data: people } = await db
    .from('people')
    .select('id')
    .or(`work_email.eq.${CANDIDATE_EMAIL},personal_email.eq.${CANDIDATE_EMAIL}`)
  for (const personId of ids(people)) {
    const planIds = ids((await db.from('plans').select('id').eq('person_id', personId)).data)
    const taskIds = planIds.length ? ids((await db.from('plan_tasks').select('id').in('plan_id', planIds)).data) : []
    await drop('handover_sends by person', db.from('handover_sends').delete().eq('person_id', personId))
    if (planIds.length) await drop('handover_sends by plan', db.from('handover_sends').delete().in('plan_id', planIds))
    await drop('it_requests by person', db.from('it_requests').delete().eq('person_id', personId))
    if (taskIds.length) await drop('it_requests by task', db.from('it_requests').delete().in('plan_task_id', taskIds))
    if (planIds.length) {
      await drop('plan_tasks', db.from('plan_tasks').delete().in('plan_id', planIds))
      await drop('plans', db.from('plans').delete().in('id', planIds))
    }
    await drop('applications → period', db.from('applications').update({ employment_period_id: null }).in('employment_period_id',
      ids((await db.from('employment_periods').select('id').eq('person_id', personId)).data)))
    await drop('employment_periods', db.from('employment_periods').delete().eq('person_id', personId))
    await drop('people', db.from('people').delete().eq('id', personId))
  }
}

/** Both jobs, their applications, offers, asks and approval steps (the steps have no FK), then the request. */
async function cleanupJobs(): Promise<void> {
  const db = serviceClient()
  const jobIds = ids((await db.from('jobs').select('id').in('title', [TITLE, BACK_TITLE])).data)
  if (jobIds.length) {
    const appIds = ids((await db.from('applications').select('id').in('job_id', jobIds)).data)
    if (appIds.length) {
      const offerIds = ids((await db.from('offers').select('id').in('application_id', appIds)).data)
      if (offerIds.length) {
        await drop('offer steps', db.from('approval_tasks').delete().eq('subject_type', 'offer').in('subject_id', offerIds))
        await drop('offers', db.from('offers').delete().in('id', offerIds))
      }
      await drop('applications', db.from('applications').delete().in('id', appIds))
    }
    const askIds = ids((await db.from('job_status_requests').select('id').in('job_id', jobIds)).data)
    if (askIds.length) await drop('job_status steps', db.from('approval_tasks').delete().eq('subject_type', 'job_status').in('subject_id', askIds))
    await drop('promotions', db.from('promotions').delete().in('job_id', jobIds))
    await drop('jobs', db.from('jobs').delete().in('id', jobIds))
  }
  const requestIds = ids((await db.from('hiring_requests').select('id').eq('title', TITLE)).data)
  if (requestIds.length) {
    await drop('request steps', db.from('approval_tasks').delete().eq('subject_type', 'request').in('subject_id', requestIds))
    await drop('hiring_requests', db.from('hiring_requests').delete().in('id', requestIds))
  }
  await drop('candidates', db.from('candidates').delete().eq('email', CANDIDATE_EMAIL))
  await drop('notifications', db.from('notifications').delete().like('title', '%E2E Full Process%'))
}

async function cleanup(): Promise<void> {
  await cleanupHiredPerson()
  await cleanupJobs()
}

/** Tomorrow at 10:00, as a datetime-local input takes it. */
function tomorrowAtTen(): string {
  const d = new Date(Date.now() + 86_400_000)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T10:00`
}

/** A date input value `days` from today (local date, as the date inputs read it). */
function inDays(days: number): string {
  const d = new Date(Date.now() + days * 86_400_000)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`
}

/** The one highlighted (primary, non-secondary) button inside `scope` has this name. */
async function expectOnlyPrimary(scope: Locator, name: string | RegExp): Promise<void> {
  const primary = scope.locator('button.button:not(.secondary)')
  await expect(primary).toHaveCount(1)
  await expect(primary).toHaveText(name)
}

test.describe.serial('the whole hiring process', () => {
  let page: Page
  let jobId = ''
  let applicationId = ''
  const START_DATE = inDays(30)

  test.beforeAll(async ({ browser }) => {
    test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')
    // The walk reads the offer token from the database; it only ever runs on a local stack.
    test.skip(process.env.E2E_TARGET !== 'local' || !LOCAL_URL.test(process.env.SUPABASE_URL ?? ''), 'Run with ./scripts/e2e-local.sh')
    await cleanup()
    page = await browser.newPage()
    await page.goto('/login')
    await page.locator('#email').fill(ADMIN_EMAIL)
    await page.locator('#password').fill(ADMIN_PASSWORD)
    await page.getByRole('button', { name: 'Sign in' }).click()
    await page.waitForURL(/\/overview/)
  })

  test.afterAll(async () => {
    await page?.close()
    await cleanup()
  })

  test('1. request a hire with every field, approve it, and Prepare job is next', async () => {
    await page.goto('/hiring')
    await page.getByRole('button', { name: 'Request a hire' }).click()
    await page.locator('#rh-company').selectOption({ label: 'Snowball' })
    await page.locator('#rh-title').fill(TITLE)
    await page.locator('#rh-headcount').fill('1')
    await page.locator('#rh-department').selectOption({ label: 'Engineering' })
    await page.locator('#rh-band-min').fill('36000')
    await page.locator('#rh-band-max').fill('48000')
    await page.locator('#rh-band-currency').selectOption('EUR')
    await page.locator('#rh-start').fill(inDays(45))
    await page.locator('#rh-manager').selectOption({ label: HIRING_MANAGER })
    await page.locator('#rh-location').fill('Skopje office')
    await page.locator('#rh-type').selectOption({ index: 1 })
    await page.locator('#rh-reason').fill('The team grows with the new warehouse.')
    await page.getByRole('button', { name: 'Request hire' }).click()

    const row = page.locator('.request-row', { hasText: TITLE })
    await expect(row.locator('.badge')).toHaveText('Pending approval')
    await row.getByRole('button', { name: 'Approve' }).click()
    await expect(row.locator('.badge')).toHaveText('Approved')
    await expectOnlyPrimary(row, 'Prepare job')
  })

  test('2. prepare the job; Setup: team, description, careers channel → Open at 03 Published', async () => {
    await page.locator('.request-row', { hasText: TITLE }).getByRole('button', { name: 'Prepare job' }).click()
    await expect(page).toHaveURL(/\/hiring\/jobs\/[0-9a-f-]{36}/)
    jobId = new URL(page.url()).pathname.split('/').pop() ?? ''
    await expect(page.getByRole('heading', { name: TITLE })).toBeVisible()
    await expect(page.getByTestId('job-status-text')).toHaveText('Status: Draft')
    await expectOnlyPrimary(page.locator('.journey-focus'), 'Go to Setup')
    await page.locator('.journey-focus').getByRole('button', { name: 'Go to Setup' }).click()

    // 1. Team: the request's Hiring Manager came with it; add a recruiter.
    const team = page.getByTestId('setup-step-team')
    await expect(team.getByTestId('setup-state')).toHaveText('Done')
    await team.locator('#team-person').selectOption({ label: TEAM_MEMBER })
    await team.locator('#team-role').selectOption('recruiter')
    await team.getByRole('button', { name: 'Add', exact: true }).click()
    await expect(team.locator('.team li', { hasText: TEAM_MEMBER })).toContainText('Recruiter')

    // 2. Description: saved, ticked, and the draft is Ready.
    const description = page.getByTestId('setup-step-description')
    await page.locator('#job-description').fill('Run the new warehouse schedule and its supplier handovers.')
    await page.getByRole('button', { name: 'Save description' }).click()
    await expect(description.locator('.step-mark')).toHaveText('✓')
    await expect(page.locator('.page-head .badge')).toHaveText('ready')

    // 3. Channels: publishing the company's own careers listing opens the job. (The
    // internal job board is switched off in Phase 1 — 0119, decision D8 — so the
    // careers page is the in-house channel there is.)
    const careers = page.locator('.channel-row', { hasText: 'Company careers page' })
    await careers.getByRole('button', { name: 'Publish' }).click()
    await expect(careers.locator('.badge')).toHaveText('live')
    await expect(page.getByTestId('setup-step-channels').locator('.step-mark')).toHaveText('✓')

    await page.getByRole('tab', { name: 'Overview' }).click()
    await expect(page.getByTestId('job-status-text')).toHaveText('Status: Open')
    await expect(page.locator('.step.current')).toHaveText(/03\s*Published/)
  })

  test('3. add a candidate: Screening, Invite to interview next, Set status offers Contacted', async () => {
    await page.getByRole('tab', { name: /^Candidates/ }).click()
    await page.getByRole('button', { name: 'Add candidate' }).click()
    await page.locator('#ac-name').fill(CANDIDATE_NAME)
    await page.locator('#ac-email').fill(CANDIDATE_EMAIL)
    await page.getByRole('button', { name: 'Save candidate' }).click()

    const row = page.locator('.application-row', { hasText: CANDIDATE_NAME })
    await expect(page.getByTestId('stage-view-screening')).toHaveAttribute('aria-current', 'page')
    await expect(row.locator('.badge')).toHaveText('Screening')
    await expectOnlyPrimary(row, 'Invite to interview')

    await row.getByText('More ▾').click()
    await row.getByRole('button', { name: 'Set status' }).click()
    const status = page.getByTestId('outreach-dialog')
    await expect(status.getByText('Contacted', { exact: true })).toBeVisible()
    await expect(status.getByText('To schedule', { exact: true })).toHaveCount(0)
    await status.getByTestId('outreach-sub-contacted').check()
    await status.getByTestId('outreach-save').click()
    await expect(status).toBeHidden()
    await expect(row.getByTestId('sub-badge')).toHaveText('Contacted')
    await expectOnlyPrimary(row, 'Invite to interview')
  })

  test('4. invite → schedule tomorrow 10:00 for 60 min → held → Make offer', async () => {
    const row = page.locator('.application-row', { hasText: CANDIDATE_NAME })
    await row.getByRole('button', { name: 'Invite to interview' }).click()
    const schedule = page.getByTestId('schedule-interview-dialog')
    await expect(schedule).toBeVisible()
    await schedule.getByLabel('When').fill(tomorrowAtTen())
    await schedule.getByLabel('Duration (minutes)').fill('60')
    await schedule.getByRole('button', { name: 'Save interview' }).click()
    await expect(schedule).toBeHidden()

    await expect(page.getByTestId('stage-view-interview')).toHaveAttribute('aria-current', 'page')
    await expect(row.locator('.badge')).toHaveText('Interview')
    await expect(row.getByTestId('row-interview')).toBeVisible()
    await expect(row.locator('[data-testid^="next-"]')).toHaveCount(0)

    await row.getByRole('button', { name: /^Interviews/ }).click()
    await page.locator('.row-detail').getByRole('button', { name: 'Mark completed' }).click()
    await expectOnlyPrimary(row, 'Make offer')
  })

  test('5. Make offer → terms → approved in My approvals → extended → accepted on /offer/:token', async ({ browser }) => {
    const db = serviceClient()
    await page.locator('.application-row', { hasText: CANDIDATE_NAME }).getByRole('button', { name: 'Make offer' }).click()
    await expect(page).toHaveURL(/\/hiring\/applications\/[0-9a-f-]{36}#candidate-offer$/)
    applicationId = new URL(page.url()).pathname.split('/').pop() ?? ''

    const offer = page.locator('#candidate-offer .offer-card')
    await offer.getByRole('button', { name: 'Draft offer' }).click()
    await offer.locator('#offer-salary').fill('42000')
    await offer.locator('#offer-currency').selectOption('EUR')
    await offer.locator('#offer-basis').selectOption('annual')
    await offer.locator('#offer-start').fill(START_DATE)
    await offer.locator('#offer-type').selectOption('full_time')
    await offer.getByRole('button', { name: 'Save terms' }).click()
    await expect(offer.locator('.offer-head .badge')).toHaveText('draft')
    const offerActions = offer.locator('.offer-body .actions')
    await expectOnlyPrimary(offerActions, 'Submit for approval')
    await offer.getByRole('button', { name: 'Submit for approval' }).click()
    await expect(offer.locator('.offer-head .badge')).toHaveText('in approval')
    await expectOnlyPrimary(offerActions, 'Approve') // the admin holds offer.approve

    // The approval waits in My approvals.
    await page.goto('/hiring?tab=approvals')
    const item = page.locator('.approvals .item', { hasText: CANDIDATE_NAME })
    await expectOnlyPrimary(item, 'Approve')
    await item.getByRole('button', { name: 'Approve' }).click()
    await expect(item).toHaveCount(0)

    await page.goto(`/hiring/applications/${applicationId}#candidate-offer`)
    await expect(offer.locator('.offer-head .badge')).toHaveText('approved')
    await expectOnlyPrimary(offerActions, /^Send offer to /)
    await offer.getByRole('button', { name: /^Send offer to / }).click()
    await expect(offer.locator('.offer-head .badge')).toHaveText('extended')
    await expectOnlyPrimary(offerActions, 'Candidate accepted')

    // Email is off locally: the link's token comes from the local database.
    const { data: sent, error } = await db
      .from('offers')
      .select('candidate_token')
      .eq('application_id', applicationId)
      .eq('status', 'extended')
      .single()
    expect(error).toBeNull()
    expect(sent?.candidate_token).toMatch(/^[0-9a-f]{64}$/)

    // The candidate is nobody signed in: a context of their own.
    const candidateContext = await browser.newContext()
    const candidate = await candidateContext.newPage()
    await candidate.goto(`/offer/${sent!.candidate_token}`)
    await expect(candidate.getByRole('heading', { name: `Your offer: ${TITLE}` })).toBeVisible()
    await candidate.getByRole('button', { name: 'Accept the offer' }).click()
    await candidate.getByTestId('offer-accept').click()
    await expect(candidate.getByRole('status')).toContainText('you accepted the offer')
    await candidateContext.close()

    await page.reload()
    await expect(offer.locator('.offer-head .badge')).toHaveText('accepted')
    await page.getByRole('link', { name: '← Back to candidates' }).click()
    await expect(page.getByTestId('stage-view-offer')).toHaveAttribute('aria-current', 'page')
    await expectOnlyPrimary(page.locator('.application-row', { hasText: CANDIDATE_NAME }), 'Confirm hire')
  })

  test('6. confirm hire → Hired, the job Filled, the onboarding plan at 06 Onboarding', async () => {
    const row = page.locator('.application-row', { hasText: CANDIDATE_NAME })
    await row.getByRole('button', { name: 'Confirm hire' }).click()
    const hire = page.getByTestId('add-employee-dialog')
    await expect(hire.locator('#ae-title')).toHaveValue(TITLE)
    await expect(hire.locator('#ae-start')).toHaveValue(START_DATE)
    await hire.getByRole('button', { name: 'Complete hire' }).click()
    await expect(hire.getByRole('heading', { name: /^Hired\./ })).toBeVisible()
    await hire.getByRole('button', { name: 'Done' }).click()

    await page.getByTestId('stage-view-hired').click()
    await expect(row.locator('.badge')).toHaveText('Hired')
    await expect(row.getByRole('link', { name: 'Open employee profile' })).toBeVisible()

    await page.getByRole('tab', { name: 'Overview' }).click()
    await expect(page.getByTestId('job-status-text')).toHaveText('Status: Filled')
    await expect(page.locator('.page-head .badge')).toHaveText('filled')

    await page.getByRole('link', { name: 'View onboarding handoff' }).click()
    await expect(page).toHaveURL(new RegExp(`/hiring/applications/${applicationId}$`))
    await page.getByRole('link', { name: 'Open onboarding' }).click()
    await expect(page).toHaveURL(/\/onboarding\/[0-9a-f-]{36}$/)
    await expect(page.locator('.step.current')).toHaveText(/06\s*Onboarding/)
  })

  test('7. a second, open job goes back to Draft once approved', async ({ browser }) => {
    const db = serviceClient()
    const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
    const { data: job, error } = await db
      .from('jobs')
      .insert({ company_id: company?.id ?? '', title: BACK_TITLE, description: 'A second role.', status: 'open' })
      .select('id')
      .single()
    if (error || !job) throw new Error(`Could not seed the open job: ${error?.message}`)

    await page.goto(`/hiring/jobs/${job.id}`)
    await expect(page.getByTestId('job-status-text')).toHaveText('Status: Open')
    await page.getByTestId('job-status-picker').selectOption({ label: 'Back to Draft' })
    await page.getByTestId('job-status-apply').click()
    const dialog = page.getByTestId('job-back-dialog')
    await dialog.getByTestId('job-back-reason').fill('The brief changed; rewrite it before it goes live again.')
    await dialog.getByTestId('job-back-send').click()
    await expect(page.getByTestId('job-back-pending')).toHaveText('Waiting for approval: back to Draft')

    // An admin may decide their own ask (0138, like decide_task), so it is listed for them too.
    await page.goto('/hiring?tab=approvals')
    await expect(page.getByRole('heading', { name: 'Waiting for you' })).toBeVisible()
    await expect(page.locator('.approvals .item', { hasText: BACK_TITLE })).toHaveCount(1)

    // The seeded hiring approver (jobs.approve) decides it, in a session of their own.
    const approverContext = await browser.newContext()
    const approver = await approverContext.newPage()
    await approver.goto('/login')
    await approver.locator('#email').fill(APPROVER_EMAIL)
    await approver.locator('#password').fill(ADMIN_PASSWORD)
    await approver.getByRole('button', { name: 'Sign in' }).click()
    await approver.waitForURL(/\/overview/)
    // They arrive the way the email sends them (0139): the link names their step, which is marked.
    const { data: approverRow } = await db.from('people').select('id').eq('work_email', APPROVER_EMAIL).single()
    const { data: note, error: noteErr } = await db
      .from('notifications')
      .select('link')
      .eq('person_id', approverRow?.id ?? '')
      .eq('kind', 'approval.task')
      .ilike('title', `%${BACK_TITLE}%`)
      .order('created_at', { ascending: false })
      .limit(1)
      .single()
    expect(noteErr).toBeNull()
    expect(note?.link).toMatch(/^\/hiring\?tab=approvals&task=[0-9a-f-]{36}$/)
    await approver.goto(note?.link ?? '')
    const item = approver.locator('.approvals .item', { hasText: BACK_TITLE })
    await expect(item).toHaveClass(/arrived/)
    await expectOnlyPrimary(item, 'Approve')
    await item.getByRole('button', { name: 'Approve' }).click()
    await expect(item).toHaveCount(0)
    await approverContext.close()

    await page.goto(`/hiring/jobs/${job.id}`)
    await expect(page.getByTestId('job-status-text')).toHaveText('Status: Draft')
    await expect(page.getByTestId('job-back-pending')).toHaveCount(0)

    // Back in Draft with its description kept: Setup offers "Make the job Ready", no re-save needed.
    await page.getByRole('tab', { name: 'Setup' }).click()
    await page.getByTestId('make-job-ready').click()
    await expect(page.getByTestId('make-job-ready')).toHaveCount(0)
    await page.getByRole('tab', { name: 'Overview' }).click()
    await expect(page.getByTestId('job-status-text')).toHaveText('Status: Ready')
  })
})
