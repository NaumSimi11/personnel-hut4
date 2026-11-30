import { readFileSync } from 'node:fs'
import { fileURLToPath, URL } from 'node:url'

/**
 * Environment for the auth service. Values come from the repo-root .env.local
 * (gitignored) with process.env taking precedence, so deployment platforms can
 * inject real env vars without the file.
 *
 * The file is skipped entirely when E2E_TARGET=local (the local Supabase
 * stack Playwright runs against) or NO_ENV_FILE=1: .env.local holds the
 * PRODUCTION project, and a key missing from the process must never be
 * filled in from it there.
 */

type Source = Record<string, string | undefined>

export function parseEnvText(raw: string): Record<string, string> {
  return Object.fromEntries(
    raw
      .split('\n')
      .filter((line) => /^[A-Z0-9_]+=/.test(line))
      .map((line) => {
        const idx = line.indexOf('=')
        return [line.slice(0, idx), line.slice(idx + 1)] as const
      }),
  )
}

export function skipsEnvFile(processEnv: Source): boolean {
  return processEnv.E2E_TARGET === 'local' || processEnv.NO_ENV_FILE === '1'
}

function readRootEnvFile(): string {
  return readFileSync(fileURLToPath(new URL('../../.env.local', import.meta.url)), 'utf8')
}

/** A lookup over the process env, falling back to the file unless skipped. */
export function createEnv(
  processEnv: Source,
  readFile: () => string = readRootEnvFile,
): (name: string) => string | undefined {
  let fileEnv: Record<string, string> = {}
  if (!skipsEnvFile(processEnv)) {
    try {
      fileEnv = parseEnvText(readFile())
    } catch {
      fileEnv = {}
    }
  }
  return (name) => processEnv[name]?.trim() || fileEnv[name]?.trim() || undefined
}

const lookup = createEnv(process.env)

export function env(name: string): string | undefined {
  return lookup(name)
}

export function requiredEnv(name: string): string {
  const value = env(name)
  if (!value) throw new Error(`${name} is not configured`)
  return value
}
