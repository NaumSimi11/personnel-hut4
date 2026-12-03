import { createClient } from '@supabase/supabase-js'
import { expect, test } from '@playwright/test'

/**
 * A booked interview is rescheduled or cancelled, not booked again (2 Dec),
 * signed in as the seeded admin on a LOCAL stack (./scripts/e2e-local.sh).
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''
const JOB_TITLE = 'E2E Reschedule Role'
const CANDIDATE_EMAIL = 'e2e-reschedule@example.test'
let applicationId = ''
let interviewId = ''

function serviceClient() {
  const url = process.env.SUPABASE_URL ?? ''
  const key = process.env.SUPABASE_SECRET_KEY ?? ''
  if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SECRET_KEY missing')
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })
}

async function cleanup(): Promise<void> {
  const db = serviceClient()
  const { data: jobs } = await db.from('jobs').select('id').eq('title', JOB_TITLE)
  const jobIds = (jobs ?? []).map((j) => j.id)
  if (jobIds.length) {
    const { data: apps } = await db.from('applications').select('id').in('job_id', jobIds)
    const appIds = (apps ?? []).map((a) => a.id)
    if (appIds.length) await db.from('applications').delete().in('id', appIds)
    await db.from('jobs').delete().in('id', jobIds)
  }
  await db.from('candidates').delete().eq('email', CANDIDATE_EMAIL)
}

test.beforeAll(async () => {
  test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')
  await cleanup()
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  const { data: job } = await db.from('jobs').insert({ company_id: company!.id, title: JOB_TITLE, status: 'open' }).select('id').single()
  const { data: cand } = await db.from('candidates').insert({ full_name: 'E2E Reschedule', email: CANDIDATE_EMAIL }).select('id').single()
  const { data: app } = await db.from('applications')
    .insert({ job_id: job!.id, company_id: company!.id, candidate_id: cand!.id, stage_key: 'interview', sub_status_key: 'interview_hr' })
    .select('id').single()
  applicationId = app!.id
  const { data: iv, error } = await db.from('interviews')
    .insert({ application_id: app!.id, company_id: company!.id, kind: 'panel', scheduled_at: '2027-03-01T09:00:00Z', duration_minutes: 60 })
    .select('id').single()
  if (error) throw new Error(error.message)
  interviewId = iv!.id
})

test.afterAll(cleanup)

test('booked: no Schedule; Reschedule moves it; Cancel interview asks, then Schedule is back', async ({ page }) => {
  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)

  await page.goto(`/hiring/applications/${applicationId}`)
  await expect(page.getByTestId(`reschedule-interview-${interviewId}`)).toBeVisible()
  await expect(page.getByTestId('schedule-interview')).toHaveCount(0)

  await page.getByTestId(`reschedule-interview-${interviewId}`).click()
  const dialog = page.getByTestId('schedule-interview-dialog')
  await expect(dialog.getByRole('heading', { name: 'Reschedule interview' })).toBeVisible()
  await dialog.locator('input[type="datetime-local"]').fill('2027-03-02T14:30')
  await dialog.getByTestId('schedule-save').click()
  await expect.poll(async () => {
    const { data } = await serviceClient().from('interviews').select('scheduled_at').eq('id', interviewId).single()
    return new Date(data!.scheduled_at).getTime()
  }).toBe(new Date('2027-03-02T14:30').getTime())
  const { count } = await serviceClient().from('interviews').select('id', { count: 'exact', head: true }).eq('application_id', applicationId)
  expect(count).toBe(1)

  await page.getByTestId(`cancel-interview-${interviewId}`).click()
  await page.getByTestId('dialog-confirm').click()
  await expect(page.getByTestId('schedule-interview')).toBeVisible()
  await expect(page.getByTestId(`reschedule-interview-${interviewId}`)).toHaveCount(0)
})
