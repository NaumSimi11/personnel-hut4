import { describe, expect, it, vi } from 'vitest'
import { createEnv, parseEnvText, skipsEnvFile } from './env.js'

// The file reader is always injected: these tests never read the real .env.local.
const FILE = 'SUPABASE_URL=https://prod.example\nRESEND_API_KEY=re_prod\n# comment\nEMPTY=\n'

describe('parseEnvText', () => {
  it('reads KEY=value lines and ignores comments', () => {
    expect(parseEnvText(FILE)).toEqual({
      SUPABASE_URL: 'https://prod.example',
      RESEND_API_KEY: 're_prod',
      EMPTY: '',
    })
  })
})

describe('createEnv', () => {
  it('prefers the process value over the file', () => {
    const env = createEnv({ SUPABASE_URL: 'http://127.0.0.1:54321' }, () => FILE)
    expect(env('SUPABASE_URL')).toBe('http://127.0.0.1:54321')
  })

  it('falls back to the file for a missing or empty process value', () => {
    const env = createEnv({ RESEND_API_KEY: '  ' }, () => FILE)
    expect(env('RESEND_API_KEY')).toBe('re_prod')
    expect(env('SUPABASE_URL')).toBe('https://prod.example')
  })

  it('never reads the file when E2E_TARGET=local', () => {
    const readFile = vi.fn(() => FILE)
    const env = createEnv({ E2E_TARGET: 'local' }, readFile)
    expect(readFile).not.toHaveBeenCalled()
    expect(env('SUPABASE_URL')).toBeUndefined()
    expect(env('RESEND_API_KEY')).toBeUndefined()
  })

  it('never reads the file when NO_ENV_FILE=1', () => {
    const readFile = vi.fn(() => FILE)
    const env = createEnv({ NO_ENV_FILE: '1', SUPABASE_URL: 'http://localhost:54321' }, readFile)
    expect(readFile).not.toHaveBeenCalled()
    expect(env('SUPABASE_URL')).toBe('http://localhost:54321')
  })

  it('treats a missing file as empty', () => {
    const env = createEnv({}, () => {
      throw new Error('ENOENT')
    })
    expect(env('SUPABASE_URL')).toBeUndefined()
  })
})

describe('skipsEnvFile', () => {
  it('only skips for the exact switches', () => {
    expect(skipsEnvFile({ E2E_TARGET: 'local' })).toBe(true)
    expect(skipsEnvFile({ NO_ENV_FILE: '1' })).toBe(true)
    expect(skipsEnvFile({ E2E_TARGET: 'prod', NO_ENV_FILE: '0' })).toBe(false)
    expect(skipsEnvFile({})).toBe(false)
  })
})
