import { createClient } from '@supabase/supabase-js'
import { expect, test } from '@playwright/test'

/**
 * Job workspace (plan 017, four tabs since plan 2026-11-30): an approved
 * request becomes a draft job with Overview · Setup · Candidates · Activity.
 * Setup is one checklist — team, description + screening questions, channels
 * (careers publish, manual posting record, out-of-date detection), promotion
 * as a separated-duties state machine (advance_promotion, migration 0012) —
 * each step ticked once done. Old ?tab= links land on their new tab. Cleans
 * up with the secret key.
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''
const REQUEST_TITLE = 'E2E Workspace Role'
const CANDIDATE_NAME = 'E2E Workspace Candidate'
const CANDIDATE_EMAIL = 'e2e-workspace-candidate@example.test'
const REVIEWER_NAME = 'E2E Workspace Reviewer'
const MANUAL_URL = 'https://jobs.example.test/workspace-role'
const POST_URL = 'https://social.example.test/posts/123'
const BACK_JOB_TITLE = 'E2E Job Back Role'

function serviceClient() {
  const url = process.env.SUPABASE_URL ?? ''
  const key = process.env.SUPABASE_SECRET_KEY ?? ''
  if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SECRET_KEY missing in ../.env.local')
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })
}

async function cleanup(): Promise<void> {
  const db = serviceClient()
  const { data: jobs } = await db.from('jobs').select('id').eq('title', REQUEST_TITLE)
  const jobIds = (jobs ?? []).map((j) => j.id)
  if (jobIds.length) {
    await db.from('promotions').delete().in('job_id', jobIds)
    const { data: apps } = await db.from('applications').select('id, candidate_id').in('job_id', jobIds)
    const appIds = (apps ?? []).map((a) => a.id)
    if (appIds.length) await db.from('application_events').delete().in('application_id', appIds)
    await db.from('applications').delete().in('job_id', jobIds)
    const candidateIds = [...new Set((apps ?? []).map((a) => a.candidate_id))]
    if (candidateIds.length) await db.from('candidates').delete().in('id', candidateIds)
    await db.from('jobs').delete().in('id', jobIds) // job_channels cascade
  }
  await db.from('candidates').delete().eq('email', CANDIDATE_EMAIL)
  await db.from('hiring_requests').delete().eq('title', REQUEST_TITLE)
  await db.from('people').delete().eq('full_name', REVIEWER_NAME)
  await cleanupBackJob()
}

/** The back-to-Draft job: its asks cascade with it; the approval steps do not (no FK). */
async function cleanupBackJob(): Promise<void> {
  const db = serviceClient()
  const { data: jobs } = await db.from('jobs').select('id').eq('title', BACK_JOB_TITLE)
  const jobIds = (jobs ?? []).map((j) => j.id)
  if (!jobIds.length) return
  const { data: asks } = await db.from('job_status_requests').select('id').in('job_id', jobIds)
  const askIds = (asks ?? []).map((q) => q.id)
  if (askIds.length) await db.from('approval_tasks').delete().eq('subject_type', 'job_status').in('subject_id', askIds)
  await db.from('jobs').delete().in('id', jobIds)
}

let reviewerId = ''

async function seed(): Promise<void> {
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  if (!company) throw new Error('Snowball not found')
  const { error } = await db.from('hiring_requests').insert({
    company_id: company.id,
    title: REQUEST_TITLE,
    headcount: 2,
    status: 'approved',
    requested_by: null,
  })
  if (error) throw new Error(`Could not seed request: ${error.message}`)
  const { data: reviewer, error: reviewerErr } = await db
    .from('people')
    .insert({ full_name: REVIEWER_NAME })
    .select('id')
    .single()
  if (reviewerErr || !reviewer) throw new Error(`Could not seed reviewer: ${reviewerErr?.message}`)
  reviewerId = reviewer.id
}

test.beforeAll(async () => {
  test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')
  await cleanup()
  await seed()
})

test.afterAll(async () => {
  await cleanup()
})

test('prepare job → describe → publish channels → promote → applications → activity', async ({ page }) => {
  const db = serviceClient()

  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()

  // 01 → a draft job with the four tabs and the stepper on step 01.
  await page.getByRole('link', { name: 'Hiring' }).click()
  await page.locator('.request-row', { hasText: REQUEST_TITLE }).getByRole('button', { name: 'Prepare job' }).click()
  await expect(page.getByRole('heading', { name: REQUEST_TITLE })).toBeVisible()
  await expect(page.locator('.page-head .badge')).toHaveText('draft')
  await expect(page.locator('.step.current')).toContainText('Hiring request')
  const jobId = new URL(page.url()).pathname.split('/').pop() ?? ''
  await expect(page.getByRole('tab')).toHaveText(['Overview', 'Setup', 'Candidates', 'Activity'])

  // A draft job: its status as text, and nothing to pick by hand.
  await expect(page.getByTestId('job-status-text')).toHaveText('Status: Draft')
  await expect(page.getByTestId('job-status-picker')).toHaveCount(0)

  // 02 — Setup is four numbered steps; nothing ticked on a fresh job.
  await page.getByRole('tab', { name: 'Setup' }).click()
  await expect(page.locator('.setup-step .step-head h2')).toHaveText(['1. Team', '2. Description', '3. Channels', '4. Promotion'])
  const descriptionStep = page.getByTestId('setup-step-description')
  await expect(descriptionStep.locator('.step-mark')).toHaveText('2')
  await expect(page.getByTestId('setup-step-promotion').getByTestId('setup-state')).toHaveText('Optional')

  // Description + screening questions bump the revision, tick step 2 and make the draft Ready.
  await page.locator('#job-description').fill('Own the warehouse schedule and supplier handovers.')
  await page.getByRole('button', { name: 'Add question' }).click()
  await page.locator('.question-row').first().locator('.question-prompt').fill('Why this role?')
  await page.getByRole('button', { name: 'Add question' }).click()
  const second = page.locator('.question-row').nth(1)
  await second.locator('.question-prompt').fill('Eligible to work in North Macedonia?')
  await second.locator('.question-kind').selectOption('yes_no')
  await page.getByRole('button', { name: 'Add question', exact: true }).click()
  const choice = page.locator('.question-row').nth(2)
  await choice.locator('.question-prompt').fill('Preferred schedule?')
  await choice.locator('.question-kind').selectOption('choice')
  await choice.getByRole('textbox', { name: 'Option 1 for question 3', exact: true }).fill('Morning')
  await choice.getByRole('textbox', { name: 'Option 2 for question 3', exact: true }).fill('Evening')
  await choice.getByRole('button', { name: 'Add option', exact: true }).click()
  await choice.getByRole('textbox', { name: 'Option 3 for question 3', exact: true }).fill('Flexible')
  await choice.getByRole('button', { name: 'Remove option 2 for question 3', exact: true }).click()
  await expect(choice.locator('.question-options')).toHaveCount(2)

  await page.getByRole('button', { name: 'Save description' }).click()
  await expect(page.getByText('Description saved')).toBeVisible()
  await expect(descriptionStep.locator('.step-mark')).toHaveText('✓')
  await expect(descriptionStep.getByTestId('setup-state')).toHaveText('Done')

  const { data: afterSave } = await db
    .from('jobs')
    .select('description_revision, screening_questions')
    .eq('id', jobId)
    .single()
  expect(afterSave?.description_revision).toBe(2)
  expect((afterSave?.screening_questions as unknown[]).length).toBe(3)
  expect((afterSave?.screening_questions as { options?: string[] }[])[2]?.options).toEqual(['Morning', 'Flexible'])

  await expect(page.locator('.page-head .badge')).toHaveText('ready')
  await expect(page.getByTestId('job-optional-stages')).toContainText('Switch off the optional stages')
  await expect(page.locator('.step.current')).toContainText('Job ready')

  // 03 — publish the careers listing (opens the job, ticks step 3) and record a manual posting.
  const careers = page.locator('.channel-row', { hasText: 'Company careers page' })
  await careers.getByRole('button', { name: 'Publish' }).click()
  await expect(careers.locator('.badge')).toHaveText('live')
  await expect(page.locator('.page-head .badge')).toHaveText('open')
  await expect(page.locator('.step.current')).toContainText('Published')
  await expect(page.getByTestId('setup-step-channels').locator('.step-mark')).toHaveText('✓')
  await expect(page.getByTestId('job-optional-stages')).toContainText('Optional stages are fixed for this job.')

  // An open job: the picker offers exactly the moves made by hand.
  await page.getByRole('tab', { name: 'Overview' }).click()
  await expect(page.getByTestId('job-status-text')).toHaveText('Status: Open')
  await expect(page.getByTestId('job-status-picker').locator('option:not([value=""])')).toHaveText([
    'On hold',
    'Closed',
    'Back to Ready',
    'Back to Draft',
  ])
  await page.getByRole('tab', { name: 'Setup' }).click()

  const manual = page.locator('.channel-row', { hasText: 'Other platform' })
  await manual.getByRole('button', { name: 'Record posting' }).click()
  await manual.locator('#manual-url').fill(MANUAL_URL)
  await manual.getByRole('button', { name: 'Save posting' }).click()
  await expect(manual.locator('.badge')).toHaveText('submitted')
  await expect(manual.getByRole('link', { name: /jobs\.example\.test/ })).toHaveAttribute('href', MANUAL_URL)

  const linkedin = page.locator('.channel-row', { hasText: 'LinkedIn' })
  await expect(linkedin).toContainText('Not connected')

  // Editing the description again flags the live listing as out of date.
  await page.locator('#job-description').fill('Own the warehouse schedule, supplier handovers and the seasonal team.')
  await page.getByRole('button', { name: 'Save description' }).click()
  await expect(page.getByText('Description saved (revision 3)')).toBeVisible()
  await expect(careers).toContainText('Out of date')

  // Promotion (Setup step 4) — request, draft, submit; the drafter cannot review their own work.
  await page.getByRole('button', { name: 'Request promotion' }).click()
  const promo = page.locator('.promotion-card', { hasText: 'LinkedIn' })
  await expect(promo.locator('.badge')).toHaveText('requested')
  await expect(page.getByTestId('setup-step-promotion').locator('.step-mark')).toHaveText('✓')
  await expect(promo).toContainText(REQUEST_TITLE) // the brief snapshot
  await promo.locator('textarea.copy').fill('Snowball is hiring a Workspace Role — join a team that ships.')
  await promo.getByRole('button', { name: 'Save draft' }).click()
  await expect(promo.locator('.badge')).toHaveText('draft')
  await promo.getByRole('button', { name: 'Submit for review' }).click()
  await expect(promo.locator('.badge')).toHaveText('in review')
  await expect(promo.getByRole('button', { name: 'Approve' })).toHaveCount(0)
  await expect(promo).toContainText('cannot review')

  // Hand the draft to another person (service role) so the admin can review it.
  const { data: promoRow } = await db.from('promotions').select('id').eq('job_id', jobId).single()
  await db.from('promotions').update({ drafted_by: reviewerId }).eq('id', promoRow?.id ?? '')
  await page.reload()
  await expect(page.getByRole('tab', { name: 'Setup', selected: true })).toBeVisible()
  await promo.getByRole('button', { name: 'Approve' }).click()
  await expect(promo.locator('.badge')).toHaveText('approved')
  await promo.locator('.publish-form input').fill(POST_URL)
  await promo.getByRole('button', { name: 'Record publication' }).click()
  await expect(promo.locator('.badge')).toHaveText('published')
  await expect(promo.getByRole('link', { name: /social\.example\.test/ })).toHaveAttribute('href', POST_URL)

  // 04 — a candidate added by hand moves the journey on.
  await page.getByRole('tab', { name: 'Candidates' }).click()
  await page.getByRole('button', { name: 'Add candidate' }).click()
  await page.locator('#ac-name').fill(CANDIDATE_NAME)
  await page.locator('#ac-email').fill(CANDIDATE_EMAIL)
  await page.getByRole('button', { name: 'Save candidate' }).click()
  await expect(page.locator('.application-row', { hasText: CANDIDATE_NAME })).toBeVisible()
  await expect(page.locator('.step.current')).toContainText('Applications')

  // An old Board link lands on Candidates.
  await page.goto(`/hiring/jobs/${jobId}?tab=board`)
  await expect(page.getByRole('tab', { name: /^Candidates/, selected: true })).toBeVisible()
  await expect(page.locator('.application-row', { hasText: CANDIDATE_NAME })).toBeVisible()
  await expect(page.getByTestId('stage-view-screening')).toHaveAttribute('aria-current', 'page')

  // An old Interviews link lands on Candidates, in the Interview view.
  await page.goto(`/hiring/jobs/${jobId}?tab=interviews`)
  await expect(page.getByRole('tab', { name: /^Candidates/, selected: true })).toBeVisible()
  await expect(page.getByTestId('stage-view-interview')).toHaveAttribute('aria-current', 'page')

  // Activity — the trail covers the job, its channels, the promotion and the application.
  await page.getByRole('tab', { name: 'Activity' }).click()
  const activity = page.locator('.activity-row')
  await expect(activity.filter({ hasText: 'Job' }).first()).toBeVisible()
  await expect(activity.filter({ hasText: 'Channel' }).first()).toBeVisible()
  await expect(activity.filter({ hasText: 'Promotion' }).first()).toBeVisible()
  await expect(activity.filter({ hasText: 'Application' }).first()).toBeVisible()
})

test('an open job goes back to Draft only through an approval', async ({ page }) => {
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  const { data: job, error } = await db
    .from('jobs')
    .insert({ company_id: company?.id ?? '', title: BACK_JOB_TITLE, status: 'open' })
    .select('id')
    .single()
  if (error || !job) throw new Error(`Could not seed the open job: ${error?.message}`)

  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)

  await page.goto(`/hiring/jobs/${job.id}`)
  await expect(page.getByTestId('job-status-text')).toHaveText('Status: Open')
  await page.getByTestId('job-status-picker').selectOption({ label: 'Back to Draft' })
  await page.getByTestId('job-status-apply').click()

  const dialog = page.getByTestId('job-back-dialog')
  await expect(dialog).toBeVisible()
  await expect(dialog.getByTestId('job-back-send')).toBeDisabled()
  await dialog.getByTestId('job-back-reason').fill('The brief changed; rewrite it before it goes live again.')
  await dialog.getByTestId('job-back-send').click()

  await expect(page.getByTestId('job-back-pending')).toHaveText('Waiting for approval: back to Draft')
  await expect(page.getByTestId('job-status-text')).toHaveText('Status: Open')
  await expect(page.getByTestId('job-status-picker').locator('option:not([value=""])')).toHaveText(['On hold', 'Closed'])

  // It holds after a reload: the ask is in the database, waiting on the request route.
  await page.reload()
  await expect(page.getByTestId('job-back-pending')).toHaveText('Waiting for approval: back to Draft')
  const { data: ask } = await db.from('job_status_requests').select('id, status, to_status').eq('job_id', job.id).single()
  expect(ask).toMatchObject({ status: 'pending', to_status: 'draft' })
  const { data: steps } = await db.from('approval_tasks').select('status').eq('subject_type', 'job_status').eq('subject_id', ask?.id ?? '')
  expect((steps ?? []).map((t) => t.status)).toEqual(['open'])

  // Withdraw it (0138 cancel_job_back): the ask is cancelled, its step stops waiting.
  await page.getByTestId('job-back-withdraw').click()
  await page.getByTestId('dialog-confirm').click()
  await expect(page.getByTestId('job-back-pending')).toHaveCount(0)
  await expect(page.getByTestId('job-status-text')).toHaveText('Status: Open')
  await expect(page.getByTestId('job-status-picker').locator('option:not([value=""])')).toHaveText([
    'On hold',
    'Closed',
    'Back to Ready',
    'Back to Draft',
  ])
  const { data: withdrawn } = await db.from('job_status_requests').select('status').eq('id', ask?.id ?? '').single()
  expect(withdrawn?.status).toBe('cancelled')
  const { data: after } = await db.from('approval_tasks').select('status').eq('subject_type', 'job_status').eq('subject_id', ask?.id ?? '')
  expect((after ?? []).map((t) => t.status)).toEqual(['superseded'])

  // A new ask is possible once the last one is withdrawn.
  await page.getByTestId('job-status-picker').selectOption({ label: 'Back to Ready' })
  await page.getByTestId('job-status-apply').click()
  await dialog.getByTestId('job-back-reason').fill('Pause the listings while the team is reshuffled.')
  await dialog.getByTestId('job-back-send').click()
  await expect(page.getByTestId('job-back-pending')).toHaveText('Waiting for approval: back to Ready')
  const { data: asks } = await db.from('job_status_requests').select('status').eq('job_id', job.id).order('created_at')
  expect((asks ?? []).map((q) => q.status)).toEqual(['cancelled', 'pending'])
})
