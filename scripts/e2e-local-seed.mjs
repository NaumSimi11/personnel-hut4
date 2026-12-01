#!/usr/bin/env node
// e2e-local-seed.mjs — create the e2e auth users on the LOCAL Supabase stack.
//
// Called by scripts/e2e-local.sh with SUPABASE_URL / SUPABASE_SECRET_KEY set
// to the local stack's values. Users are made through the GoTrue admin API
// (email confirmed, must_change_password false, so sign-in lands on Home and
// not on the change-password screen). Running it again resets the passwords.
// supabase/tests/seed-e2e.sql then links people, grants and the admin to them.

const LOCAL_URL = /^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?(\/|$)/

// The emails match supabase/tests/seed-e2e.sql; the password comes from the
// caller (E2E_USER_PASSWORD), which also writes it to .env.e2e-local.
const E2E_USERS = [
  { email: 'e2e-admin@peopleos.test', name: 'E2E Admin' },
  { email: 'e2e-hiring-manager@peopleos.test', name: 'E2E Hiring Manager' },
  { email: 'e2e-recruiter@peopleos.test', name: 'E2E Recruiter' },
  { email: 'e2e-approver@peopleos.test', name: 'E2E Hiring Approver' },
]

function config() {
  const url = (process.env.SUPABASE_URL ?? '').trim().replace(/\/$/, '')
  const key = (process.env.SUPABASE_SECRET_KEY ?? '').trim()
  if (!LOCAL_URL.test(url)) {
    throw new Error(`Refusing to seed: SUPABASE_URL "${url || '(unset)'}" is not a local stack.`)
  }
  if (!key) throw new Error('SUPABASE_SECRET_KEY is not set.')
  const password = process.env.E2E_USER_PASSWORD ?? ''
  if (password.length < 8) throw new Error('E2E_USER_PASSWORD is not set (8+ characters).')
  return { url, key, password }
}

async function admin({ url, key }, method, path, body) {
  const res = await fetch(`${url}/auth/v1/admin${path}`, {
    method,
    headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  })
  const text = await res.text()
  let json = {}
  try {
    json = text ? JSON.parse(text) : {}
  } catch {
    throw new Error(`${method} ${path} answered ${res.status} with a non-JSON body: ${text.slice(0, 500)}`)
  }
  return { status: res.status, json }
}

function attributes(user, password) {
  return {
    email: user.email,
    password,
    email_confirm: true,
    user_metadata: { full_name: user.name },
    app_metadata: { must_change_password: false },
  }
}

async function findUserId(cfg, email) {
  const { status, json } = await admin(cfg, 'GET', '/users?page=1&per_page=1000')
  if (status !== 200) throw new Error(`Listing users failed (${status}): ${JSON.stringify(json)}`)
  return (json.users ?? []).find((u) => u.email === email)?.id
}

async function ensureUser(cfg, user) {
  const created = await admin(cfg, 'POST', '/users', attributes(user, cfg.password))
  if (created.status === 200 || created.status === 201) return 'created'

  const id = await findUserId(cfg, user.email)
  if (!id) {
    throw new Error(`Creating ${user.email} failed (${created.status}): ${JSON.stringify(created.json)}`)
  }
  const updated = await admin(cfg, 'PUT', `/users/${id}`, attributes(user, cfg.password))
  if (updated.status !== 200) {
    throw new Error(`Updating ${user.email} failed (${updated.status}): ${JSON.stringify(updated.json)}`)
  }
  return 'reset'
}

async function main() {
  const cfg = config()
  for (const user of E2E_USERS) {
    const outcome = await ensureUser(cfg, user)
    console.log(`[e2e-local-seed] ${user.email}: ${outcome}`)
  }
}

main().catch((error) => {
  console.error(`[e2e-local-seed] ${error instanceof Error ? error.message : error}`)
  process.exit(1)
})
