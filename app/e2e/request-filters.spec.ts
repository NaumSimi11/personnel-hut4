import { createClient } from '@supabase/supabase-js'
import { expect, test } from '@playwright/test'

/**
 * Hiring requests filter by status with a click, and each row shows its job's
 * status (2 Dec), signed in as the seeded admin on a LOCAL stack.
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''
const TITLE = 'E2E Request Filter Closed'
let requestId = ''

function serviceClient() {
  const url = process.env.SUPABASE_URL ?? ''
  const key = process.env.SUPABASE_SECRET_KEY ?? ''
  if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SECRET_KEY missing')
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })
}

async function cleanup(): Promise<void> {
  const db = serviceClient()
  const { data } = await db.from('hiring_requests').select('id').eq('title', TITLE)
  const ids = (data ?? []).map((r) => r.id)
  if (!ids.length) return
  await db.from('jobs').delete().in('hiring_request_id', ids)
  await db.from('hiring_requests').delete().in('id', ids)
}

test.beforeAll(async () => {
  test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')
  await cleanup()
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  if (!company) throw new Error('Snowball not found')
  const { data: req, error } = await db.from('hiring_requests').insert({ company_id: company.id, title: TITLE, status: 'approved' }).select('id').single()
  if (error || !req) throw new Error(`Could not seed request: ${error?.message}`)
  requestId = req.id
  const job = await db.from('jobs').insert({ company_id: company.id, title: TITLE, status: 'closed', hiring_request_id: req.id })
  if (job.error) throw new Error(job.error.message)
})

test.afterAll(cleanup)

test('a closed position reads "Job: Closed" and the Job closed filter finds it', async ({ page }) => {
  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)

  await page.goto('/hiring?tab=requests')
  const row = page.getByTestId(`request-${requestId}`)
  await expect(row.getByTestId(`request-job-status-${requestId}`)).toHaveText('Job: Closed')

  await page.getByTestId('request-filter-closed').click()
  await expect(page).toHaveURL(/status=closed/)
  await expect(row).toBeVisible()
  await page.getByTestId('request-filter-all').click()
  await expect(row).toBeVisible()
  if (await page.getByTestId('request-filter-submitted').count()) {
    await page.getByTestId('request-filter-submitted').click()
    await expect(row).toHaveCount(0)
  }
})

test('cancel an approved request, then Reopen brings it and its job back', async ({ page }) => {
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  const { data: req } = await db.from('hiring_requests').insert({ company_id: company!.id, title: TITLE, status: 'approved' }).select('id').single()
  const { data: job } = await db.from('jobs')
    .insert({ company_id: company!.id, title: TITLE, status: 'open', hiring_request_id: req!.id })
    .select('id').single()

  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)

  await page.goto('/hiring?tab=requests')
  await page.getByTestId(`cancel-request-${req!.id}`).click()
  await page.locator('#dialog-reason').fill('Budget frozen.')
  await page.getByTestId('dialog-confirm').click()
  const row = page.getByTestId(`request-${req!.id}`)
  await expect(row.getByTestId(`request-job-status-${req!.id}`)).toHaveText('Job: Closed')
  await expect(row.getByTestId(`open-job-${req!.id}`)).toBeVisible()

  await row.getByTestId(`reopen-request-${req!.id}`).click()
  await page.getByTestId('dialog-confirm').click()
  await expect(row.getByTestId(`request-job-status-${req!.id}`)).toHaveText('Job: Open')
  const { data: after } = await db.from('jobs').select('status').eq('id', job!.id).single()
  expect(after?.status).toBe('open')
})

test('Delete on a cancelled request takes its closed job and applications with it', async ({ page }) => {
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  const { data: req } = await db.from('hiring_requests').insert({ company_id: company!.id, title: TITLE, status: 'cancelled', cancel_reason: 'test' }).select('id').single()
  const { data: job } = await db.from('jobs')
    .insert({ company_id: company!.id, title: TITLE, status: 'closed', hiring_request_id: req!.id })
    .select('id').single()
  const { data: cand } = await db.from('candidates').insert({ full_name: 'E2E Delete With Job' }).select('id').single()
  const app = await db.from('applications').insert({ job_id: job!.id, company_id: company!.id, candidate_id: cand!.id, stage_key: 'screening', sub_status_key: 'sourced' })
  if (app.error) throw new Error(app.error.message)

  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)

  await page.goto('/hiring?tab=requests')
  await expect(page.getByTestId(`delete-request-${req!.id}`)).toBeEnabled()
  await page.getByTestId(`delete-request-${req!.id}`).click()
  await page.getByTestId('dialog-confirm').click()
  await expect(page.getByTestId(`request-${req!.id}`)).toHaveCount(0)
  const { data: jobs } = await db.from('jobs').select('id').eq('id', job!.id)
  expect(jobs ?? []).toHaveLength(0)
  const { data: kept } = await db.from('candidates').select('id').eq('id', cand!.id)
  expect(kept ?? []).toHaveLength(1)
  await db.from('candidates').delete().eq('id', cand!.id)
})

test('a candidate on positions: Delete lists them and offers Archive or Delete everything', async ({ page }) => {
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  const { data: job } = await db.from('jobs').insert({ company_id: company!.id, title: TITLE, status: 'open' }).select('id').single()
  const { data: cand } = await db.from('candidates').insert({ full_name: 'E2E Archive Or Delete' }).select('id').single()
  const app = await db.from('applications').insert({ job_id: job!.id, company_id: company!.id, candidate_id: cand!.id, stage_key: 'interview', sub_status_key: 'interview_hr' })
  if (app.error) throw new Error(app.error.message)

  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)

  await page.goto(`/hiring/candidates/${cand!.id}`)
  await expect(page.getByTestId('candidate-delete')).toBeEnabled()
  await page.getByTestId('candidate-delete').click()
  await expect(page.getByTestId('dialog-items')).toContainText(TITLE)
  await expect(page.getByTestId('dialog-alternative')).toHaveText('Archive')
  await page.getByTestId('dialog-confirm').click()
  await page.waitForURL(/tab=pool/)
  const { data: gone } = await db.from('candidates').select('id').eq('id', cand!.id)
  expect(gone ?? []).toHaveLength(0)
  await db.from('jobs').delete().eq('id', job!.id)
})
