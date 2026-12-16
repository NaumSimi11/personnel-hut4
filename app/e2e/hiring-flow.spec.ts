import { createClient } from '@supabase/supabase-js'
import { expect, test, type Page } from '@playwright/test'

/**
 * Candidates by stage, one next button (plan 2026-11-30, Task 5). One
 * candidate walks Screening → Interview → Offer without leaving the job's
 * Candidates tab except for the offer terms: invite opens the schedule form
 * in place, the row opens to its interviews to mark one held, and Make offer
 * goes to the terms and back. A second candidate shows that cancelling the
 * schedule form leaves them under Interview with "Schedule interview". Seeds
 * one open Snowball job; cleans before and after with the secret key.
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''
const JOB_TITLE = 'E2E Hiring Flow Role'
const NAME_PREFIX = 'E2E Flow '
const EMAIL_PREFIX = 'e2e-flow-'

function serviceClient() {
  const url = process.env.SUPABASE_URL ?? ''
  const key = process.env.SUPABASE_SECRET_KEY ?? ''
  if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SECRET_KEY missing in ../.env.local')
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })
}

let jobId = ''

async function cleanup(): Promise<void> {
  const db = serviceClient()
  const { data: jobs } = await db.from('jobs').select('id').eq('title', JOB_TITLE)
  const jobIds = (jobs ?? []).map((j) => j.id)
  if (jobIds.length) {
    const { data: apps } = await db.from('applications').select('id').in('job_id', jobIds)
    const appIds = (apps ?? []).map((a) => a.id)
    if (appIds.length) {
      await db.from('application_events').delete().in('application_id', appIds)
      await db.from('applications').delete().in('id', appIds) // interviews and offers cascade
    }
    await db.from('jobs').delete().in('id', jobIds)
  }
  await db.from('candidates').delete().like('email', `${EMAIL_PREFIX}%`)
}

async function seed(): Promise<void> {
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  if (!company) throw new Error('Snowball not found')
  const { data: job, error } = await db
    .from('jobs')
    .insert({ company_id: company.id, title: JOB_TITLE, description: 'Hiring flow role', status: 'open' })
    .select('id')
    .single()
  if (error || !job) throw new Error(`Could not seed job: ${error?.message}`)
  jobId = job.id
}

test.beforeAll(async () => {
  test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')
  await cleanup()
  await seed()
})

test.afterAll(async () => {
  await cleanup()
})

async function signIn(page: Page): Promise<void> {
  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)
}

/** Adds a candidate from the Candidates tab and returns their row in the Screening view. */
async function addCandidate(page: Page, name: string) {
  await page.goto(`/hiring/jobs/${jobId}?tab=candidates`)
  await page.getByRole('button', { name: 'Add candidate' }).click()
  await page.locator('#ac-name').fill(`${NAME_PREFIX}${name}`)
  await page.locator('#ac-email').fill(`${EMAIL_PREFIX}${name.toLowerCase()}@example.test`)
  await page.getByRole('button', { name: 'Save candidate' }).click()
  const row = page.locator('.application-row', { hasText: `${NAME_PREFIX}${name}` })
  await expect(row).toBeVisible()
  return row
}

/** Tomorrow at 10:00, as a datetime-local input takes it. */
function tomorrowAtTen(): string {
  const d = new Date(Date.now() + 86_400_000)
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T10:00`
}

test('one candidate walks screening → interview → offer from the Candidates tab', async ({ page }) => {
  await signIn(page)
  const row = await addCandidate(page, 'Ada')

  // Screening: one primary button, Invite to interview, and Reject beside it.
  await expect(page.getByTestId('stage-view-screening')).toHaveAttribute('aria-current', 'page')
  await expect(row.getByRole('button', { name: 'Invite to interview' })).toBeVisible()
  await expect(row.getByRole('button', { name: 'Reject' })).toBeVisible()
  await expect(row.locator('button.button.small-btn:not(.secondary)')).toHaveCount(1)

  // Set status (under More) lists only Screening's statuses.
  await row.getByText('More ▾').click()
  await row.getByRole('button', { name: 'Set status' }).click()
  const statusDialog = page.getByTestId('outreach-dialog')
  await expect(statusDialog).toBeVisible()
  await expect(statusDialog.getByText('Contacted', { exact: true })).toBeVisible()
  await expect(statusDialog.getByText('To schedule', { exact: true })).toHaveCount(0)
  await statusDialog.getByRole('button', { name: 'Cancel' }).click()
  await expect(statusDialog).toBeHidden()

  // Invite: the schedule form opens in place; saving books the interview.
  await row.getByRole('button', { name: 'Invite to interview' }).click()
  const schedule = page.getByTestId('schedule-interview-dialog')
  await expect(schedule).toBeVisible()
  await schedule.getByLabel('When').fill(tomorrowAtTen())
  await schedule.getByRole('button', { name: 'Save interview' }).click()
  await expect(schedule).toBeHidden()

  // Under Interview: no next button while the interview is still to be held; the interview is listed.
  await expect(page).toHaveURL(/stage=interview/)
  await expect(row.locator('.badge')).toHaveText('Interview')
  await expect(row.getByTestId('row-interview')).toBeVisible()
  await expect(row.getByTestId('sub-badge')).toHaveText(/^Interview booked /)
  await expect(row.locator('[data-testid^="next-"]')).toHaveCount(0)

  // Open the row: mark the interview held, and Make offer appears.
  await row.getByRole('button', { name: /^Interviews/ }).click()
  await page.locator('.row-detail').getByRole('button', { name: 'Mark completed' }).click()
  await expect(row.getByRole('button', { name: 'Make offer' })).toBeVisible()

  // Make offer: on to the offer terms, then back to the Offer view.
  await row.getByRole('button', { name: 'Make offer' }).click()
  await expect(page).toHaveURL(/\/hiring\/applications\/[^/]+#candidate-offer$/)
  await expect(page.locator('#candidate-offer')).toBeVisible()
  await page.getByRole('link', { name: '← Back to candidates' }).click()
  await expect(page).toHaveURL(new RegExp(`/hiring/jobs/${jobId}\\?tab=candidates&stage=offer$`))
  await expect(page.getByTestId('stage-view-offer')).toHaveAttribute('aria-current', 'page')
  const offerRow = page.locator('.application-row', { hasText: `${NAME_PREFIX}Ada` })
  await expect(offerRow).toBeVisible()

  // No offer drafted yet: "Open offer" is the row's one primary, and it leads to the terms.
  const primary = offerRow.locator('.button:not(.secondary)')
  await expect(primary).toHaveCount(1)
  await expect(primary).toHaveText('Open offer')
  await offerRow.getByRole('link', { name: 'Open offer' }).click()
  await expect(page).toHaveURL(/\/hiring\/applications\/[^/]+#candidate-offer$/)
  await expect(page.locator('#candidate-offer')).toBeVisible()
})

test('invite then cancel leaves the candidate in Screening', async ({ page }) => {
  await signIn(page)
  const row = await addCandidate(page, 'Bea')

  await row.getByRole('button', { name: 'Invite to interview' }).click()
  const schedule = page.getByTestId('schedule-interview-dialog')
  await expect(schedule).toBeVisible()
  await schedule.getByRole('button', { name: 'Cancel' }).click()
  await expect(schedule).toBeHidden()

  await expect(page).toHaveURL(/stage=screening/)
  await expect(row.locator('.badge')).toHaveText('Screening')
  await expect(row.getByRole('button', { name: 'Invite to interview' })).toBeVisible()

  // The DB agrees: still in Screening, no interview booked.
  const db = serviceClient()
  const { data: app } = await db
    .from('applications')
    .select('stage_key, in_play, interviews(id), candidate:candidates!inner(email)')
    .eq('job_id', jobId)
    .eq('candidate.email', `${EMAIL_PREFIX}bea@example.test`)
    .single()
  expect(app?.stage_key).toBe('screening')
  expect(app?.in_play).toBe(true)
  expect(app?.interviews).toEqual([])
})
