import { createClient } from '@supabase/supabase-js'
import { expect, test } from '@playwright/test'

/**
 * A candidate's close is on the record and can be undone (0140), signed in as
 * the seeded admin on a LOCAL stack (./scripts/e2e-local.sh):
 *
 *   1. an extended offer shows only the candidate's answer — no Withdraw offer;
 *   2. "Candidate declined" closes the application: "Offer declined" in red,
 *      on the application, the job's Candidates tab and the talent pool;
 *   3. Reopen returns the candidate to Offer made;
 *   4. Withdraw application, up in the header at any stage, closes it again
 *      and takes the live offer with it.
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''
const JOB_TITLE = 'E2E Close And Reopen Role'
const CANDIDATE_NAME = 'E2E Reopen Candidate'
const CANDIDATE_EMAIL = 'e2e-reopen-candidate@example.test'

let applicationId = ''
let candidateId = ''
let jobId = ''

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
    if (appIds.length) {
      const { data: offers } = await db.from('offers').select('id').in('application_id', appIds)
      const offerIds = (offers ?? []).map((o) => o.id)
      if (offerIds.length) await db.from('approval_tasks').delete().eq('subject_type', 'offer').in('subject_id', offerIds)
      await db.from('offers').delete().in('application_id', appIds)
      await db.from('application_events').delete().in('application_id', appIds)
      await db.from('applications').delete().in('id', appIds)
    }
    await db.from('jobs').delete().in('id', jobIds)
  }
  await db.from('candidates').delete().eq('email', CANDIDATE_EMAIL)
}

async function seed(): Promise<void> {
  const db = serviceClient()
  const { data: company } = await db.from('companies').select('id').eq('short_code', 'SNOW').single()
  if (!company) throw new Error('Snowball not found')
  const { data: job } = await db.from('jobs').insert({ company_id: company.id, title: JOB_TITLE, description: 'Reopen role', status: 'open' }).select('id').single()
  const { data: candidate } = await db.from('candidates').insert({ full_name: CANDIDATE_NAME, email: CANDIDATE_EMAIL }).select('id').single()
  const { data: app, error } = await db
    .from('applications')
    .insert({ job_id: job!.id, company_id: company.id, candidate_id: candidate!.id, stage_key: 'interview', sub_status_key: 'interview_hr' })
    .select('id')
    .single()
  if (error || !app) throw new Error(`Could not seed application: ${error?.message}`)
  // Into Offer the way the app moves it, so the history holds the step Reopen returns to.
  const moved = await db.from('applications').update({ stage_key: 'offer', sub_status_key: 'offer_made' }).eq('id', app.id)
  if (moved.error) throw new Error(moved.error.message)
  await db.from('application_events').insert({
    application_id: app.id, kind: 'stage_change', from_stage_key: 'interview', to_stage_key: 'offer',
    from_sub_status_key: 'interview_hr', to_sub_status_key: 'offer_made',
  })
  const offer = await db.from('offers').insert({
    application_id: app.id, company_id: company.id, status: 'extended',
    terms: { salary: 40000, currency: 'EUR', period: 'annual', start_date: '2027-01-01', employment_type: 'full_time' },
  })
  if (offer.error) throw new Error(offer.error.message)
  applicationId = app.id
  candidateId = candidate!.id
  jobId = job!.id
}

test.beforeAll(async () => {
  test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')
  await cleanup()
  await seed()
})

test.afterAll(async () => {
  await cleanup()
})

test('declined → red everywhere → Reopen → Withdraw application', async ({ page }) => {
  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.waitForURL(/\/overview/)

  // 1. Extended: the candidate's answer, nothing else.
  await page.goto(`/hiring/applications/${applicationId}#candidate-offer`)
  const offerCard = page.locator('#candidate-offer')
  await expect(offerCard.getByRole('button', { name: 'Candidate declined' })).toBeVisible()
  await expect(offerCard.getByRole('button', { name: 'Withdraw offer' })).toHaveCount(0)

  // 2. Declined: the application says so, in red.
  await offerCard.getByRole('button', { name: 'Candidate declined' }).click()
  await page.locator('#dialog-reason').fill('Took another job.')
  await page.getByTestId('dialog-confirm').click()
  await expect(page.getByTestId('sub-badge')).toHaveText('Offer declined')
  await expect(page.getByTestId('sub-badge')).toHaveClass(/red/)
  await expect(page.getByTestId('withdraw-application')).toHaveCount(0)

  // …on the job's Candidates tab, with Reopen…
  // No ?stage=: the tab opens where the candidate is, not on an empty Screening.
  await page.goto(`/hiring/jobs/${jobId}?tab=candidates`)
  await expect(page.getByTestId('stage-view-offer')).toHaveClass(/active/)
  await expect(page.getByTestId('stage-closed-offer')).toHaveText('1 closed')
  await expect(page.getByTestId('closed-group')).toBeVisible()
  await expect(page.getByTestId(`reopen-${applicationId}`)).toBeVisible()
  await expect(page.getByTestId('closed-group').getByTestId('sub-badge')).toHaveText('Offer declined')

  // …and in the talent pool.
  await page.goto(`/hiring/candidates/${candidateId}`)
  await expect(page.getByTestId(`candidate-status-${applicationId}`)).toHaveText('Offer declined')
  await expect(page.getByTestId(`candidate-status-${applicationId}`)).toHaveClass(/red/)

  // 3. Reopen: back to Offer made.
  await page.goto(`/hiring/applications/${applicationId}`)
  await page.getByTestId('reopen-application').click()
  await expect(page.getByTestId('sub-badge')).toHaveText('Offer made')
  await expect(page.getByTestId('reopen-application')).toHaveCount(0)

  // 4. Withdraw application from the header.
  await page.getByTestId('withdraw-application').click()
  const dialog = page.getByTestId('reject-dialog')
  await dialog.getByTestId('reject-status-withdrawn_offer').check()
  await dialog.locator('button[type="submit"]').click()
  await expect(page.getByTestId('sub-badge')).toHaveText('Withdrawn')
  await expect(page.getByTestId('sub-badge')).toHaveClass(/red/)
  await expect(page.getByTestId('reopen-application')).toBeVisible()

  // 4b. Take back on the talent pool works even though the application moved on:
  //     it says why, then deletes that application (2 Dec).
  const db2 = serviceClient()
  const { data: job2 } = await db2.from('jobs').insert({ company_id: (await db2.from('jobs').select('company_id').eq('id', jobId).single()).data!.company_id, title: JOB_TITLE, status: 'open' }).select('id').single()
  const { data: app2 } = await db2.from('applications')
    .insert({ job_id: job2!.id, company_id: (await db2.from('jobs').select('company_id').eq('id', jobId).single()).data!.company_id, candidate_id: candidateId, stage_key: 'interview', sub_status_key: 'interview_hr', owner_id: null })
    .select('id').single()
  await page.goto(`/hiring/candidates/${candidateId}`)
  await expect(page.getByTestId(`candidate-detach-${app2!.id}`)).toBeEnabled()
  await page.getByTestId(`candidate-detach-${app2!.id}`).click()
  await expect(page.getByText('Take it back anyway')).toBeVisible()
  await page.getByTestId('dialog-confirm').click()
  await expect(page.getByTestId(`candidate-detach-${app2!.id}`)).toHaveCount(0)
  await db2.from('jobs').delete().eq('id', job2!.id)

  // 5. A closed job goes with its candidates; the candidate stays in the pool.
  const closed = await serviceClient().from('jobs').update({ status: 'closed' }).eq('id', jobId)
  if (closed.error) throw new Error(closed.error.message)
  await page.goto(`/hiring/jobs/${jobId}`)
  await expect(page.getByTestId('job-delete')).toBeEnabled()
  await page.getByTestId('job-delete').click()
  await page.getByTestId('dialog-confirm').click()
  await page.waitForURL(/\/hiring\?.*tab=openings/)
  const { data: gone } = await serviceClient().from('jobs').select('id').eq('id', jobId)
  expect(gone ?? []).toHaveLength(0)
  const { data: kept } = await serviceClient().from('candidates').select('id').eq('id', candidateId)
  expect(kept ?? []).toHaveLength(1)
})
