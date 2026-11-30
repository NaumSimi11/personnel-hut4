import { expect, test } from '@playwright/test'

/**
 * Smoke test for the local Supabase target (scripts/e2e-local.sh): the seeded
 * admin signs in, lands in the workspace (not on the change-password screen),
 * is linked to their person row and is recognised as an admin.
 */

const ADMIN_EMAIL = process.env.TEST_USER_EMAIL ?? ''
const ADMIN_PASSWORD = process.env.TEST_USER_PASSWORD ?? ''

test('the seeded admin signs in and sees the workspace', async ({ page }) => {
  // Asserts on the local seed (E2E Admin), so it only runs on the local target.
  test.skip(process.env.E2E_TARGET !== 'local', 'Local target only (scripts/e2e-local.sh)')
  test.skip(!ADMIN_EMAIL || !ADMIN_PASSWORD, 'Set TEST_USER_EMAIL / TEST_USER_PASSWORD')

  await page.goto('/login')
  await page.locator('#email').fill(ADMIN_EMAIL)
  await page.locator('#password').fill(ADMIN_PASSWORD)
  await page.getByRole('button', { name: 'Sign in' }).click()

  const nav = page.getByRole('navigation', { name: 'Workspace' })
  await expect(nav.getByRole('link', { name: 'Hiring' })).toBeVisible()
  await expect(page).not.toHaveURL(/\/login|password/)
  // Kudos shows for admins (or people.view): the platform_admins row counts.
  await expect(nav.getByTestId('nav-kudos')).toBeVisible()
  await expect(page.locator('.sidebar-bottom')).toContainText('E2E Admin')
})
