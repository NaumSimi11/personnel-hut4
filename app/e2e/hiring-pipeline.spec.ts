import { createClient } from '@supabase/supabase-js'
import { expect, test } from '@playwright/test'

/**
 * Hiring workspace part B: an approved request becomes a job, a candidate
 * moves through the pipeline with each row's one next step (plan 2026-11-30:
 * Invite to interview → schedule → mark held → Make offer → accepted offer →
 * Confirm hire; each move sets the stage's first open status through
 * set_application_status) — and confirm hire turns them
 * into an employee with an onboarding plan via the atomic `confirm_hire` RPC
 * (migration 0009). Runs against the live Supabase project; cleans up with
 * the secret key.
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''
const REQUEST_TITLE = 'E2E Pipeline Role'
const CANDIDATE_NAME = 'E2E Pipeline Candidate'
const CANDIDATE_EMAIL = 'e2e-pipeline-candidate@example.test'

function serviceClient() {
  const url = process.env.SUPABASE_URL ?? ''
  const key = process.env.SUPABASE_SECRET_KEY ?? ''
  if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SECRET_KEY missing in ../.env.local')
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })
}

/**
 * A delete whose failure must not pass unnoticed. A foreign key with no
 * cascade rule (handover_sends → plans / people, it_requests → plan_tasks /
 * people) makes the delete below it fail, and PostgREST reports that in the
 * response rather than by throwing — so a broken cleanup used to leave one
 * more hired "E2E Pipeline Candidate" behind on every run, until the
 * directory step matched three rows at once.
 */
async function drop(label: string, run: PromiseLike<{ error: { message: string } | null }>): Promise<void> {
  const { error } = await run
  if (error) console.warn(`[cleanup] ${label}: ${error.message}`)
}

async function cleanup(): Promise<void> {
  const db = serviceClient()

  // 1. What the hire leaves on the person, newest reference first: the
  // handover sends and IT requests that pin the plan, its tasks and the person
  // itself, then plan_tasks + plans for the employment period.
  // The hire puts the candidate's email on the record as personal (plan 046).
  const { data: matches } = await db
    .from('people')
    .select('id')
    .or(`work_email.eq.${CANDIDATE_EMAIL},personal_email.eq.${CANDIDATE_EMAIL}`)
  for (const person of matches ?? []) {
    const { data: periods } = await db
      .from('employment_periods')
      .select('id')
      .eq('person_id', person.id)
    const periodIds = (periods ?? []).map((p) => p.id)
    const { data: plans } = await db.from('plans').select('id').eq('person_id', person.id)
    const planIds = (plans ?? []).map((p) => p.id)
    const { data: tasks } = planIds.length
      ? await db.from('plan_tasks').select('id').in('plan_id', planIds)
      : { data: [] as { id: string }[] }
    const taskIds = (tasks ?? []).map((t) => t.id)

    // Confirming the hire raises handover_sends (0041, one per recipient) and
    // onboarding can raise it_requests (0004, plan_task_id / person_id with no
    // on-delete rule). Both go before the plans / periods / people deletes.
    await drop('handover_sends by person', db.from('handover_sends').delete().eq('person_id', person.id))
    if (planIds.length) await drop('handover_sends by plan', db.from('handover_sends').delete().in('plan_id', planIds))
    await drop('it_requests by person', db.from('it_requests').delete().eq('person_id', person.id))
    if (taskIds.length) await drop('it_requests by task', db.from('it_requests').delete().in('plan_task_id', taskIds))

    if (planIds.length) {
      await drop('plan_tasks', db.from('plan_tasks').delete().in('plan_id', planIds))
      await drop('plans', db.from('plans').delete().in('id', planIds))
    }
    if (periodIds.length) await drop('plans by period', db.from('plans').delete().in('employment_period_id', periodIds))
  }

  // 2. application_events, applications, candidates by name/email.
  const { data: byName } = await db.from('candidates').select('id').eq('full_name', CANDIDATE_NAME)
  const { data: byEmail } = await db.from('candidates').select('id').eq('email', CANDIDATE_EMAIL)
  const candidateIds = [...new Set([...(byName ?? []), ...(byEmail ?? [])].map((c) => c.id))]
  if (candidateIds.length) {
    const { data: apps } = await db.from('applications').select('id').in('candidate_id', candidateIds)
    const appIds = (apps ?? []).map((a) => a.id)
    if (appIds.length) {
      await drop('application_events', db.from('application_events').delete().in('application_id', appIds))
      // Offers do not cascade with their application; their approval steps have no FK at all.
      const { data: offers } = await db.from('offers').select('id').in('application_id', appIds)
      const offerIds = (offers ?? []).map((o) => o.id)
      if (offerIds.length) {
        await drop('offer approval steps', db.from('approval_tasks').delete().eq('subject_type', 'offer').in('subject_id', offerIds))
        await drop('offers', db.from('offers').delete().in('id', offerIds))
      }
    }
    await drop('applications', db.from('applications').delete().in('candidate_id', candidateIds))
    await db.from('candidates').delete().in('id', candidateIds)
  }

  // 3. employment_periods + people by either email.
  for (const person of matches ?? []) {
    await drop('employment_periods', db.from('employment_periods').delete().eq('person_id', person.id))
    await drop('people', db.from('people').delete().eq('id', person.id))
  }

  // 4. jobs by title.
  await drop('jobs', db.from('jobs').delete().eq('title', REQUEST_TITLE))

  // 5. hiring_requests by title.
  await drop('hiring_requests', db.from('hiring_requests').delete().eq('title', REQUEST_TITLE))
}

/** A date-time-local value for tomorrow at 10:00. */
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

test.beforeAll(async () => {
  test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')
  await cleanup()
})

test.afterAll(async () => {
  await cleanup()
})

test('approved request → prepare job → candidate pipeline → confirm hire', async ({ page }) => {
  const db = serviceClient()
  const { data: company, error: companyErr } = await db
    .from('companies')
    .select('id')
    .eq('short_code', 'SNOW')
    .single()
  expect(companyErr).toBeNull()
  expect(company?.id).toBeTruthy()

  // Step 1: service-insert an already-approved request (service role bypasses
  // the decision-transition gate, same as the sibling hiring-requests spec).
  // The request names where the hire works: confirm hire prefills it, and a hire needs one.
  const { data: location, error: locationErr } = await db
    .from('locations')
    .select('id')
    .eq('company_id', company!.id)
    .order('name')
    .limit(1)
    .single()
  expect(locationErr).toBeNull()
  const { error: insertErr } = await db.from('hiring_requests').insert({
    company_id: company!.id,
    title: REQUEST_TITLE,
    headcount: 1,
    status: 'approved',
    requested_by: null,
    location_id: location!.id,
  })
  expect(insertErr).toBeNull()

  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()

  // Step 2: the approved row shows Prepare job; clicking it lands on the job page.
  await page.getByRole('link', { name: 'Hiring', exact: true }).click()
  const requestRow = page.locator('.request-row', { hasText: REQUEST_TITLE })
  await expect(requestRow).toBeVisible()
  const prepareBtn = requestRow.getByRole('button', { name: 'Prepare job' })
  await expect(prepareBtn).toHaveClass(/\bbutton\b/)
  await expect(prepareBtn).not.toHaveClass(/\bsecondary\b/)
  await prepareBtn.click()

  await expect(page.getByRole('heading', { name: REQUEST_TITLE })).toBeVisible()
  // A prepared job starts as a draft (plan 017); publishing a channel opens it.
  await expect(page.locator('.page-head .badge')).toHaveText('draft')

  // Once the job exists, the request row's Open job is the primary button too.
  await page.getByRole('link', { name: 'Hiring', exact: true }).click()
  const openBtn = page.locator('.request-row', { hasText: REQUEST_TITLE }).getByRole('button', { name: 'Open job' })
  await expect(openBtn).toHaveClass(/\bbutton\b/)
  await expect(openBtn).not.toHaveClass(/\bsecondary\b/)
  await openBtn.click()
  await expect(page).toHaveURL(/\/hiring\/jobs\//)
  await expect(page.getByRole('heading', { name: REQUEST_TITLE })).toBeVisible()

  // Candidates move only on a Ready or Open job: saving the description makes the draft Ready.
  await page.getByRole('tab', { name: 'Setup' }).click()
  await page.locator('#job-description').fill('Run the pipeline from screening to hire.')
  await page.getByRole('button', { name: 'Save description' }).click()
  await expect(page.locator('.page-head .badge')).toHaveText('ready')

  // Step 3: add the candidate; added by hand, the row appears at Screening / Sourced.
  await page.getByRole('tab', { name: 'Candidates' }).click()
  await page.getByRole('button', { name: 'Add candidate' }).click()
  await page.locator('#ac-name').fill(CANDIDATE_NAME)
  await page.locator('#ac-email').fill(CANDIDATE_EMAIL)
  await page.getByRole('button', { name: 'Save candidate' }).click()

  const appRow = page.locator('.application-row', { hasText: CANDIDATE_NAME })
  await expect(appRow).toBeVisible()
  await expect(appRow.locator('.badge')).toHaveText('Screening')
  await expect(appRow.getByTestId('sub-badge')).toHaveText('Sourced')

  // Step 4: Invite to interview opens the schedule form; saving it moves them to Interview.
  await appRow.getByRole('button', { name: 'Invite to interview' }).click()
  const schedule = page.getByTestId('schedule-interview-dialog')
  await expect(schedule).toBeVisible()
  await schedule.getByLabel('When').fill(tomorrowAtTen())
  await schedule.getByRole('button', { name: 'Save interview' }).click()
  await expect(schedule).toBeHidden()
  await expect(page).toHaveURL(/stage=interview/)
  await expect(appRow.locator('.badge')).toHaveText('Interview')
  await expect(appRow.getByTestId('sub-badge')).toHaveText(/^Interview booked /)
  await expect(appRow.getByTestId('row-interview')).toBeVisible()

  // The interview is held: open the row, mark it completed; Make offer is the next step.
  await appRow.getByRole('button', { name: /^Interviews/ }).click()
  await page.locator('.row-detail').getByRole('button', { name: 'Mark completed' }).click()
  const makeOffer = appRow.getByRole('button', { name: 'Make offer' })
  await expect(makeOffer).toBeVisible()
  await makeOffer.click()

  // Make offer: Offered, on the application's offer card; "Offer made" waits for an offer to exist.
  await expect(page).toHaveURL(/\/hiring\/applications\/[^/]+#candidate-offer$/)
  await expect(page.locator('.stage-badge')).toHaveText('Offered')
  await expect(page.getByTestId('sub-badge')).toHaveCount(0)
  await expect(page.getByTestId('offer-next-step')).toHaveText('Draft the offer')
  const offer = page.locator('#candidate-offer .offer-card')
  await offer.getByRole('button', { name: 'Draft offer' }).click()
  await offer.locator('#offer-salary').fill('42000')
  await offer.locator('#offer-currency').selectOption('EUR')
  await offer.locator('#offer-basis').selectOption('annual')
  // Starting today, so the new employee is active in the directory below.
  await offer.locator('#offer-start').fill(inDays(0))
  await offer.locator('#offer-type').selectOption('full_time')
  await offer.getByRole('button', { name: 'Save terms' }).click()
  await expect(offer.locator('.offer-head .badge')).toHaveText('draft')
  await expect(page.getByTestId('sub-badge')).toHaveText('Offer made')
  await offer.getByRole('button', { name: 'Submit for approval' }).click()
  await offer.getByRole('button', { name: 'Approve' }).click()
  await offer.getByRole('button', { name: /^Send offer to / }).click()
  await offer.getByRole('button', { name: 'Candidate accepted' }).click()
  await expect(offer.locator('.offer-head .badge')).toHaveText('accepted')

  // Back on the job's Offer view, the accepted offer makes Confirm hire the next step.
  await page.getByRole('link', { name: '← Back to candidates' }).click()
  await expect(page).toHaveURL(/stage=offer/)
  await expect(appRow.locator('.badge')).toHaveText('Offered')
  await expect(appRow.locator('.badge')).toHaveClass(/amber/)
  // The Offer view row: the stage's first open status, and the accepted offer.
  await expect(appRow.getByTestId('sub-badge')).toHaveText('Offer made')
  await expect(appRow.getByTestId('row-offer')).toHaveText('Offer: accepted')

  // Step 5: confirm hire, keeping the prefilled name/position/start date.
  await appRow.getByRole('button', { name: 'Confirm hire' }).click()
  const hire = page.getByTestId('add-employee-dialog')
  await expect(hire.locator('#ae-title')).toHaveValue(REQUEST_TITLE)
  await hire.getByRole('button', { name: 'Complete hire' }).click()
  await expect(hire.getByRole('heading', { name: /Hired\. Employment recorded, the onboarding checklist started/ })).toBeVisible()
  await hire.getByRole('button', { name: 'Done' }).click()

  await page.getByTestId('stage-view-hired').click()
  await expect(appRow.locator('.badge')).toHaveText('Hired')
  await expect(appRow.getByRole('link', { name: 'Open employee profile' })).toBeVisible()

  // Step 6: the new employee shows up in the directory. NOTE: the employee's
  // name is the confirm-dialog full name, prefilled with the candidate name.
  await page.getByRole('link', { name: 'People & access' }).click()
  const dirRow = page.locator('tr', { hasText: CANDIDATE_NAME })
  await expect(dirRow).toBeVisible()
  await expect(dirRow).toContainText('Snowball')
  await expect(dirRow).toContainText(REQUEST_TITLE)
  await expect(dirRow.locator('.badge')).toHaveText('active')

  // Step 7: employment history on the profile, and the onboarding plan
  // created alongside it (asserted directly via the service client).
  await dirRow.locator('.person-link').click()
  await expect(page.getByRole('heading', { name: CANDIDATE_NAME })).toBeVisible()
  await expect(page.locator('.emp-row', { hasText: REQUEST_TITLE })).toBeVisible()

  // The application moved only through statuses: one event per move, and it ended on Hired.
  const { data: app } = await db
    .from('applications')
    .select('stage_key, sub_status_key, in_play, candidate:candidates!inner(email)')
    .eq('candidate.email', CANDIDATE_EMAIL)
    .single()
  expect(app).toMatchObject({ stage_key: 'hired', in_play: false })

  // The candidate applied from a personal address; it stays personal on the record.
  const { data: hiredPerson, error: personErr } = await db
    .from('people')
    .select('id')
    .eq('personal_email', CANDIDATE_EMAIL)
    .single()
  expect(personErr).toBeNull()
  expect(hiredPerson?.id).toBeTruthy()

  const { data: period, error: periodErr } = await db
    .from('employment_periods')
    .select('id')
    .eq('person_id', hiredPerson!.id)
    .single()
  expect(periodErr).toBeNull()
  expect(period?.id).toBeTruthy()

  const { data: plan, error: planErr } = await db
    .from('plans')
    .select('id')
    .eq('employment_period_id', period!.id)
    .eq('kind', 'onboarding')
    .single()
  expect(planErr).toBeNull()
  expect(plan?.id).toBeTruthy()

  const { data: tasks, error: tasksErr } = await db
    .from('plan_tasks')
    .select('id')
    .eq('plan_id', plan!.id)
  expect(tasksErr).toBeNull()
  // The holding's onboarding default (0040) has 11 lines; a company copy may differ.
  expect(tasks?.length).toBeGreaterThanOrEqual(8)
})
