import { createClient } from '@supabase/supabase-js'
import { expect, test } from '@playwright/test'
import { answerReason } from './support/dialogs'

/**
 * Candidate review, part two (plan 018b): schedule an interview with a
 * panel, score it blind (a panel member sees colleagues' scorecards only
 * after submitting their own), build an offer, take it through approval by
 * someone else, extend, accept, and confirm the hire with the agreed start
 * date. Seeds with the service client; cleans up before and after.
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''
const JOB_TITLE = 'E2E Interview Role'
const CANDIDATE_NAME = 'E2E Interview Candidate'
const CANDIDATE_EMAIL = 'e2e-interview-candidate@example.test'
const COLLEAGUE_NAME = 'E2E Interview Colleague'
const START_DATE = '2026-12-01'

function serviceClient() {
  const url = process.env.SUPABASE_URL ?? ''
  const key = process.env.SUPABASE_SECRET_KEY ?? ''
  if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SECRET_KEY missing in ../.env.local')
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })
}

let applicationId = ''
let colleagueId = ''
/** The signed-in admin's name, read from the database so the spec runs on any stack. */
let adminName = ''

/**
 * A delete whose failure must not pass unnoticed: a foreign key with no
 * cascade rule (handover_sends → plans / people, it_requests → plan_tasks /
 * people) makes the delete below it fail, and PostgREST reports that in the
 * response rather than by throwing — so the hired candidate stayed behind.
 */
async function drop(label: string, run: PromiseLike<{ error: { message: string } | null }>): Promise<void> {
  const { error } = await run
  if (error) console.warn(`[cleanup] ${label}: ${error.message}`)
}

async function cleanup(): Promise<void> {
  const db = serviceClient()
  // The hire creates a person + employment + onboarding plan for the candidate,
  // and puts the candidate's email on the record as personal (plan 046) — so
  // both address columns are asked for.
  const { data: hired } = await db
    .from('people')
    .select('id')
    .or(`work_email.eq.${CANDIDATE_EMAIL},personal_email.eq.${CANDIDATE_EMAIL}`)
  for (const p of hired ?? []) {
    const { data: plans } = await db.from('plans').select('id').eq('person_id', p.id)
    const planIds = (plans ?? []).map((x) => x.id)
    const { data: tasks } = planIds.length
      ? await db.from('plan_tasks').select('id').in('plan_id', planIds)
      : { data: [] as { id: string }[] }
    const taskIds = (tasks ?? []).map((t) => t.id)
    // Confirming the hire raises handover_sends (0041) and onboarding can raise
    // it_requests (0004); neither FK cascades, so they pin the plan, its tasks
    // and the person. They go before the plans / periods / people deletes.
    await drop('handover_sends by person', db.from('handover_sends').delete().eq('person_id', p.id))
    if (planIds.length) await drop('handover_sends by plan', db.from('handover_sends').delete().in('plan_id', planIds))
    await drop('it_requests by person', db.from('it_requests').delete().eq('person_id', p.id))
    if (taskIds.length) await drop('it_requests by task', db.from('it_requests').delete().in('plan_task_id', taskIds))
    if (planIds.length) await drop('plan_tasks', db.from('plan_tasks').delete().in('plan_id', planIds))
    await drop('plans', db.from('plans').delete().eq('person_id', p.id))
  }
  const { data: jobs } = await db.from('jobs').select('id').eq('title', JOB_TITLE)
  const jobIds = (jobs ?? []).map((j) => j.id)
  if (jobIds.length) {
    const { data: apps } = await db.from('applications').select('id, candidate_id').in('job_id', jobIds)
    const appIds = (apps ?? []).map((a) => a.id)
    if (appIds.length) {
      await db.from('scorecards').delete().in('application_id', appIds)
      await db.from('interviews').delete().in('application_id', appIds)
      await db.from('offers').delete().in('application_id', appIds)
      await db.from('application_events').delete().in('application_id', appIds)
      await db.from('applications').update({ employment_period_id: null }).in('id', appIds)
    }
    await db.from('applications').delete().in('job_id', jobIds)
    const candidateIds = [...new Set((apps ?? []).map((a) => a.candidate_id))]
    if (candidateIds.length) await db.from('candidates').delete().in('id', candidateIds)
    await db.from('jobs').delete().in('id', jobIds)
  }
  // The periods go last: the applications that pointed at them are nulled or
  // deleted above, so nothing is left holding the person.
  for (const p of hired ?? []) {
    await drop('employment_periods', db.from('employment_periods').delete().eq('person_id', p.id))
    await drop('people', db.from('people').delete().eq('id', p.id))
  }
  await db.from('candidates').delete().eq('email', CANDIDATE_EMAIL)
  await db.from('people').delete().eq('full_name', COLLEAGUE_NAME)
}

async function seed(): Promise<void> {
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  if (!company) throw new Error('Snowball not found')
  const { data: job } = await db
    .from('jobs')
    .insert({ company_id: company.id, title: JOB_TITLE, description: 'Interview role', status: 'open' })
    .select('id')
    .single()
  const { data: candidate } = await db
    .from('candidates')
    .insert({ full_name: CANDIDATE_NAME, email: CANDIDATE_EMAIL })
    .select('id')
    .single()
  const { data: app, error } = await db
    .from('applications')
    .insert({ job_id: job!.id, company_id: company.id, candidate_id: candidate!.id, stage_key: 'interview' })
    .select('id')
    .single()
  if (error || !app) throw new Error(`Could not seed application: ${error?.message}`)
  applicationId = app.id
  const { data: colleague } = await db.from('people').insert({ full_name: COLLEAGUE_NAME }).select('id').single()
  colleagueId = colleague!.id
  const { data: admin, error: adminErr } = await db.from('people').select('full_name').eq('work_email', ADMIN_EMAIL).single()
  if (adminErr || !admin) throw new Error(`Could not find the signed-in admin: ${adminErr?.message}`)
  adminName = admin.full_name
}

test.beforeAll(async () => {
  test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')
  await cleanup()
  await seed()
})

test.afterAll(async () => {
  await cleanup()
})

test('interview → blind scorecards → offer approved by someone else → accepted → hired', async ({ page }) => {
  const db = serviceClient()

  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)
  await page.goto(`/hiring/applications/${applicationId}`)
  await expect(page.getByRole('heading', { name: CANDIDATE_NAME })).toBeVisible()

  // Schedule a technical interview with the admin and a colleague on the panel.
  const interviews = page.locator('.card', { hasText: 'Interviews' })
  await interviews.getByRole('button', { name: 'Schedule interview' }).click()
  await interviews.getByLabel('Kind').selectOption('technical')
  await interviews.getByLabel('When').fill('2026-10-05T10:00')
  await interviews.getByLabel('Duration (minutes)').fill('60')
  await interviews.getByLabel('Location or link').fill('Meet — link in calendar')
  await interviews.getByLabel('Panel').selectOption([{ label: adminName }, { label: COLLEAGUE_NAME }])
  await interviews.getByRole('button', { name: 'Save interview' }).click()
  const interview = interviews.locator('.interview-card', { hasText: 'Technical' })
  await expect(interview).toBeVisible()
  await expect(interview).toContainText(COLLEAGUE_NAME)

  // The colleague scores first (service role, as them). The admin is on the
  // panel and has not scored, so that card is hidden until they submit.
  const { data: ivRow } = await db.from('interviews').select('id').eq('application_id', applicationId).single()
  await db.from('scorecards').insert({
    interview_id: ivRow!.id,
    application_id: applicationId,
    company_id: (await db.from('applications').select('company_id').eq('id', applicationId).single()).data!.company_id,
    author_id: colleagueId,
    ratings: [{ criterion_id: 'role_skills', label: 'Role skills', rating: 4, evidence: 'Shipped it' }],
    recommendation: 'strong_yes',
    summary: 'Hire.',
  })
  await page.reload()
  await expect(interview.locator('.scorecard-row')).toHaveCount(0)
  await expect(interview).toContainText('hidden until you submit')

  // Submit my scorecard: every criterion rated, a recommendation, a summary.
  await interview.getByRole('button', { name: 'Write scorecard' }).click()
  const form = interview.locator('.scorecard-form')
  for (const [criterion, rating] of [
    ['role_skills', '3'],
    ['problem_solving', '4'],
    ['communication', '3'],
    ['values', '4'],
  ] as const) {
    await form.locator(`input[name="rating-${criterion}"][value="${rating}"]`).check()
  }
  await form.locator('#sc-evidence-role_skills').fill('Walked through a real migration.')
  await form.locator('#sc-recommendation').selectOption('yes')
  await form.locator('#sc-summary').fill('Solid; would want a reference on delivery pace.')
  await form.getByRole('button', { name: 'Submit scorecard' }).click()

  // Now both cards are visible, and the tally shows two recommendations.
  await expect(interview.locator('.scorecard-row')).toHaveCount(2)
  await expect(interview.locator('.scorecard-row', { hasText: COLLEAGUE_NAME })).toContainText('Strong yes')
  await expect(interview.locator('.scorecard-row', { hasText: adminName })).toContainText('Yes')
  await expect(interview.getByRole('button', { name: 'Write scorecard' })).toHaveCount(0)

  // Offer: build terms, submit, cannot approve own; hand authorship to the
  // colleague, approve, extend, accept.
  await page.locator('.decision-panel').getByRole('button', { name: 'Prepare offer' }).click()
  await expect(page.locator('.stage-badge')).toHaveText('Offered')
  const offer = page.locator('.offer-card')
  await offer.getByRole('button', { name: 'Draft offer' }).click()
  await offer.locator('#offer-salary').fill('52000')
  await offer.locator('#offer-currency').selectOption('EUR')
  await offer.locator('#offer-basis').selectOption('annual')
  await offer.locator('#offer-start').fill(START_DATE)
  await offer.locator('#offer-type').selectOption('full_time')
  await offer.getByRole('button', { name: 'Save terms' }).click()
  await expect(offer.locator('.offer-head .badge')).toHaveText('draft')
  await offer.getByRole('button', { name: 'Submit for approval' }).click()
  await expect(offer.locator('.offer-head .badge')).toHaveText('in approval')
  // Since migration 0046 the author may approve their own offer: a company this
  // size often has one person holding offer.approve, and the split rule stopped
  // the offer moving rather than adding a second pair of eyes.
  await expect(offer.getByRole('button', { name: 'Approve' })).toHaveCount(1)

  // The colleague's path still matters, so exercise it: withdraw this one and
  // let the colleague's offer (seeded as them) carry on. Authorship is
  // immutable — it is set by the server on insert. It is seeded as a draft and
  // submitted through advance_offer: since 0104 only that door opens the
  // approval steps (app.start_approval); an offer inserted straight into
  // in_approval has no step for Approve to decide.
  await offer.getByRole('button', { name: 'Withdraw offer' }).click()
  await answerReason(page, 'Colleague will own this offer')
  await expect(offer.getByText('Previous offers (1)')).toBeVisible()
  const { data: appRow } = await db.from('applications').select('company_id').eq('id', applicationId).single()
  const { error: seedOfferErr } = await db.from('offers').insert({
    application_id: applicationId,
    company_id: appRow!.company_id,
    terms: { salary: 52000, currency: 'EUR', pay_basis: 'annual', start_date: START_DATE, employment_type: 'full_time' },
    created_by: colleagueId,
    status: 'draft',
  })
  expect(seedOfferErr).toBeNull()
  await page.reload()
  await expect(offer.locator('.offer-head .badge')).toHaveText('draft')
  await expect(offer).toContainText(`Drafted by ${COLLEAGUE_NAME}`)
  await offer.getByRole('button', { name: 'Submit for approval' }).click()
  await expect(offer.locator('.offer-head .badge')).toHaveText('in approval')
  await offer.getByRole('button', { name: 'Approve' }).click()
  await expect(offer.locator('.offer-head .badge')).toHaveText('approved')
  await offer.getByRole('button', { name: 'Mark as extended' }).click()
  await expect(offer.locator('.offer-head .badge')).toHaveText('extended')
  await offer.getByRole('button', { name: 'Candidate accepted' }).click()
  await expect(offer.locator('.offer-head .badge')).toHaveText('accepted')

  // Confirm hire is prefilled with the agreed start date.
  await page.locator('.decision-panel').getByRole('button', { name: 'Confirm hire' }).click()
  const hire = page.getByTestId('add-employee-dialog')
  await expect(hire.locator('#ae-start')).toHaveValue(START_DATE)
  // A hire names where they work (0132); the seeded job has no request to bring it, so
  // one of the company's existing locations is typed in.
  const { data: location, error: locationErr } = await db
    .from('locations')
    .select('name')
    .eq('company_id', appRow!.company_id)
    .order('name')
    .limit(1)
    .single()
  expect(locationErr).toBeNull()
  await hire.locator('#ae-location').fill(location!.name)
  await hire.getByRole('button', { name: 'Complete hire' }).click()
  await expect(hire.getByRole('heading', { name: /Hired\. Employment recorded, the onboarding checklist started/ })).toBeVisible()
  await hire.getByRole('button', { name: 'Done' }).click()
  await expect(page.locator('.stage-badge')).toHaveText('Hired')

  const { data: period } = await db
    .from('employment_periods')
    .select('start_date, job_title')
    .eq('id', (await db.from('applications').select('employment_period_id').eq('id', applicationId).single()).data!.employment_period_id!)
    .single()
  expect(period?.start_date).toBe(START_DATE)
  expect(period?.job_title).toBe(JOB_TITLE)
})
