import { readFileSync } from 'node:fs'
import { fileURLToPath, URL } from 'node:url'
import { defineConfig } from '@playwright/test'

// E2E_TARGET=local (set by scripts/e2e-local.sh): a throwaway Supabase stack
// in Docker, its values in the repo-root .env.e2e-local. Without it, the
// suite targets the real project configured in .env.local, as before.
const LOCAL_TARGET = process.env.E2E_TARGET === 'local'

// E2E runs against the real Supabase project with a real test user; the
// credentials live in the repo-root .env.local (gitignored), never here.
function loadRootEnv(file = '../.env.local'): Record<string, string> {
  const raw = readFileSync(fileURLToPath(new URL(file, import.meta.url)), 'utf8')
  // Split on either line ending: a CRLF file would otherwise leave a trailing
  // "\r" on every value, which sign-in tolerates but exact DB lookups don't.
  return Object.fromEntries(
    raw
      .split(/\r?\n/)
      .filter((line) => /^[A-Z0-9_]+=/.test(line))
      .map((line) => {
        const idx = line.indexOf('=')
        return [line.slice(0, idx), line.slice(idx + 1).trim()] as const
      }),
  )
}

const env = loadRootEnv(LOCAL_TARGET ? '../.env.e2e-local' : '../.env.local')
process.env.TEST_USER_EMAIL = env.TEST_USER_EMAIL ?? ''
process.env.TEST_USER_PASSWORD = env.TEST_USER_PASSWORD ?? ''
// For test cleanup only (deleting the invited E2E account afterwards).
process.env.SUPABASE_URL = env.SUPABASE_URL ?? ''
process.env.SUPABASE_SECRET_KEY = env.SUPABASE_SECRET_KEY ?? ''

const LOCAL_URL = /^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?(\/|$)/
// Every key the app, the auth service and the tests read; scripts/e2e-local.sh
// checks the same list. An empty one would let a server fill it from .env.local.
const LOCAL_REQUIRED_KEYS = [
  'VITE_SUPABASE_URL', 'VITE_SUPABASE_PUBLISHABLE_KEY', 'SUPABASE_URL', 'SUPABASE_PUBLISHABLE_KEY',
  'SUPABASE_SECRET_KEY', 'SUPABASE_JWKS_URL', 'SUPABASE_DB_URL', 'APP_BASE_URL',
  'COMPANY_EMAIL_DOMAINS', 'EMAIL_FROM', 'RESEND_API_KEY', 'TEST_USER_EMAIL', 'TEST_USER_PASSWORD',
] as const
if (LOCAL_TARGET) {
  const missing = LOCAL_REQUIRED_KEYS.filter((key) => !(env[key] ?? '').trim())
  if (missing.length) {
    throw new Error(
      `Refusing to run E2E_TARGET=local: ${missing.join(', ')} empty in .env.e2e-local. ` +
        'Run ./scripts/e2e-local.sh, which writes it from the local stack.',
    )
  }
  // The local target must never reach a hosted project, even when run without
  // the script: both URLs have to be loopback.
  for (const key of ['SUPABASE_URL', 'VITE_SUPABASE_URL'] as const) {
    if (!LOCAL_URL.test(env[key] ?? '')) {
      throw new Error(
        `Refusing to run E2E_TARGET=local: ${key} in .env.e2e-local is ` +
          `"${env[key] || 'unset'}", not http://127.0.0.1 or http://localhost. ` +
          'Run ./scripts/e2e-local.sh, which writes it from the local stack.',
      )
    }
  }
}

// The suite builds a service-key client — which bypasses row-level security —
// and its teardown hard-deletes people. The only Supabase project configured
// here is the one the deployed app serves, so a run mutates live records.
//
// That is deliberate, but it must never happen by accident: a stray `npm run
// test:e2e` has already removed people out from under someone using the app,
// leaving notifications pointing at records that no longer exist. So the run
// takes an explicit acknowledgement rather than a silent assumption.
if (!LOCAL_TARGET && (env.E2E_ALLOW_PRODUCTION ?? '').trim().toLowerCase() !== 'true') {
  throw new Error(
    'Refusing to run E2E: these tests write to — and delete from — the live ' +
      `Supabase project (${env.SUPABASE_URL || 'SUPABASE_URL unset'}), which is ` +
      'the same one the deployed app serves.\n\n' +
      'If that is what you intend, set E2E_ALLOW_PRODUCTION=true in .env.local. ' +
      'To keep production untouched, point SUPABASE_URL and ' +
      'VITE_SUPABASE_URL at a separate project first.',
  )
}

// Local ports differ from the dev defaults (5199 / 8787) so a developer's dev
// server — wired to production — is never picked up, and nothing is reused.
const APP_PORT = LOCAL_TARGET ? 5299 : 5199
const API_PORT = LOCAL_TARGET ? 8797 : 8787
// Every local value goes to both servers explicitly (process env beats the
// .env.local fallback in Vite). E2E_TARGET=local makes server/src/env.ts skip
// .env.local altogether, and Resend gets a dummy key whatever the file says,
// so no real mail can go out.
const serverEnv = LOCAL_TARGET
  ? {
      ...env,
      E2E_TARGET: 'local',
      RESEND_API_KEY: 're_local_disabled',
      PORT: String(API_PORT),
      E2E_API_PORT: String(API_PORT),
    }
  : undefined

export default defineConfig({
  testDir: './e2e',
  timeout: 60000,
  workers: 1, // flows share one live database; keep them sequential
  use: { baseURL: `http://localhost:${APP_PORT}` },
  webServer: [
    {
      command: `npm run dev -- --port ${APP_PORT} --strictPort`,
      url: `http://localhost:${APP_PORT}/login`,
      reuseExistingServer: !LOCAL_TARGET,
      timeout: 30000,
      ...(serverEnv ? { env: serverEnv } : {}),
    },
    {
      // The privileged auth service (invite / reset / change password).
      command: 'npm run dev --prefix ../server',
      url: `http://127.0.0.1:${API_PORT}/api/health`,
      reuseExistingServer: !LOCAL_TARGET,
      timeout: 30000,
      ...(serverEnv ? { env: serverEnv } : {}),
    },
  ],
})
