import { describe, expect, it } from 'vitest'
import {
  HONEYPOT_FIELD,
  RateLimiter,
  serialised,
  applicationInput,
  checkAnswers,
  isDuplicateApplication,
  isShortCode,
  phoneKey,
  linkedinKey,
  isHoneypotTripped,
  publicBrief,
  publicPrivacyNotice,
  publicCompany,
  referenceFor,
  validateCv,
} from './careers.js'
import { multipartLimitMessage } from './careersRoutes.js'

describe('RateLimiter', () => {
  it('allows up to the limit inside the window, then refuses until it slides', () => {
    let now = 1_000_000
    const limiter = new RateLimiter({ max: 3, windowMs: 60_000, now: () => now })
    expect(limiter.allow('ip:1')).toBe(true)
    expect(limiter.allow('ip:1')).toBe(true)
    expect(limiter.allow('ip:1')).toBe(true)
    expect(limiter.allow('ip:1')).toBe(false)
    expect(limiter.allow('ip:2')).toBe(true) // independent keys
    now += 60_001
    expect(limiter.allow('ip:1')).toBe(true)
  })
})

describe('applicationInput', () => {
  const good = {
    name: '  Jamie Taylor ',
    email: 'Jamie@Example.test',
    phone: '',
    answers: JSON.stringify([{ question_id: 'q1', answer: ' yes ' }]),
    consent: 'true',
  }

  it('normalises name and email and parses the answers JSON', () => {
    const parsed = applicationInput.safeParse(good)
    expect(parsed.success).toBe(true)
    if (parsed.success) {
      expect(parsed.data.name).toBe('Jamie Taylor')
      expect(parsed.data.email).toBe('jamie@example.test')
      expect(parsed.data.answers).toEqual([{ question_id: 'q1', answer: 'yes' }])
      expect(parsed.data.consent).toBe(true)
    }
  })

  it('requires consent, a valid email and a name', () => {
    expect(applicationInput.safeParse({ ...good, consent: 'false' }).success).toBe(false)
    expect(applicationInput.safeParse({ ...good, email: 'nope' }).success).toBe(false)
    expect(applicationInput.safeParse({ ...good, name: 'J' }).success).toBe(false)
  })

  it('treats missing or malformed answers as none', () => {
    const parsed = applicationInput.safeParse({ ...good, answers: 'not json' })
    expect(parsed.success).toBe(true)
    if (parsed.success) expect(parsed.data.answers).toEqual([])
  })
})

describe('isHoneypotTripped', () => {
  it('trips when the hidden field carries anything, and is not named like an autofill target', () => {
    expect(HONEYPOT_FIELD).not.toMatch(/website|url|phone|email|name|address/i)
    expect(isHoneypotTripped({ [HONEYPOT_FIELD]: '' })).toBe(false)
    expect(isHoneypotTripped({})).toBe(false)
    expect(isHoneypotTripped({ [HONEYPOT_FIELD]: 'http://spam.example' })).toBe(true)
  })
})

describe('validateCv', () => {
  it('accepts PDF and Word up to 10 MB, refuses the rest', () => {
    expect(validateCv({ mimetype: 'application/pdf', size: 10 * 1024 * 1024, filename: 'cv.pdf' })).toBeNull()
    expect(validateCv({ mimetype: 'image/png', size: 10, filename: 'cv.png' })).toBe(
      'Attach your CV as a PDF or Word document.',
    )
    expect(validateCv({ mimetype: 'application/pdf', size: 10 * 1024 * 1024 + 1, filename: 'cv.pdf' })).toBe(
      'Your CV must be 10 MB or smaller.',
    )
  })
})

describe('publicCompany / publicBrief', () => {
  const company = {
    id: 'c1',
    name: 'Snowball',
    short_code: 'SNOW',
    website: 'https://snowball.example',
    brand: { logo_path: 'c1/logo-1.png', accent_color: '#3e744e', tagline: 'Snow for everyone', secret: 'x' },
  }

  it('exposes only public brand facts, with the logo as a public URL', () => {
    const out = publicCompany(company, 'https://proj.supabase.co')
    expect(out).toEqual({
      name: 'Snowball',
      code: 'SNOW',
      website: 'https://snowball.example',
      tagline: 'Snow for everyone',
      accentColor: '#3e744e',
      logoUrl: 'https://proj.supabase.co/storage/v1/object/public/company-logos/c1/logo-1.png',
    })
  })

  it('strips internal job fields and keeps only the question shape candidates need', () => {
    const out = publicBrief({
      id: 'j1',
      title: 'Coordinator',
      description: 'Own the schedule.',
      screening_questions: [
        { id: 'q1', prompt: 'Why?', kind: 'text', required: true, internalNote: 'x' },
        { id: 'q2', prompt: 'Notice', kind: 'choice', required: false, options: ['Now', '1 month'] },
      ],
      scorecard_criteria: [{ id: 'x', label: 'secret' }],
      status: 'open',
    })
    expect(out).toEqual({
      id: 'j1',
      title: 'Coordinator',
      description: 'Own the schedule.',
      questions: [
        { id: 'q1', prompt: 'Why?', kind: 'text', required: true },
        { id: 'q2', prompt: 'Notice', kind: 'choice', required: false, options: ['Now', '1 month'] },
      ],
    })
  })
})

describe('isDuplicateApplication', () => {
  it('is true only when an application to the same job is still in play', () => {
    expect(isDuplicateApplication([{ in_play: false }])).toBe(false)
    expect(isDuplicateApplication([{ in_play: false }, { in_play: true }])).toBe(true)
    expect(isDuplicateApplication([])).toBe(false)
  })
})

describe('referenceFor', () => {
  it('is a short, upper-case, unambiguous token from the application id', () => {
    expect(referenceFor('9a1b2c3d-0000-4000-8000-000000000000')).toBe('9A1B2C3D')
  })
})

describe('RateLimiter eviction', () => {
  it('forgets keys whose attempts have all expired, so memory is bounded', () => {
    let now = 0
    const limiter = new RateLimiter({ max: 2, windowMs: 1000, now: () => now })
    for (let i = 0; i < 50; i++) limiter.allow(`email:${i}`)
    expect(limiter.size).toBe(50)
    now += 1001
    limiter.allow('email:new')
    expect(limiter.size).toBe(1)
  })
})

describe('checkAnswers', () => {
  const questions = [
    { id: 'q-why', prompt: 'Why?', kind: 'text', required: true },
    { id: 'q-eligible', prompt: 'Eligible?', kind: 'yes_no', required: true },
    { id: 'q-notice', prompt: 'Notice', kind: 'choice', required: false, options: ['Now', '1 month'] },
  ]

  it('accepts complete, well-formed answers and drops unknown questions', () => {
    const out = checkAnswers(questions, [
      { question_id: 'q-why', answer: 'Growth' },
      { question_id: 'q-eligible', answer: 'yes' },
      { question_id: 'q-notice', answer: '1 month' },
      { question_id: 'q-ghost', answer: 'x' },
    ])
    expect(out).toEqual({
      ok: true,
      answers: [
        { question_id: 'q-why', answer: 'Growth' },
        { question_id: 'q-eligible', answer: 'yes' },
        { question_id: 'q-notice', answer: '1 month' },
      ],
    })
  })

  it('refuses a missing required answer, naming the question', () => {
    expect(checkAnswers(questions, [{ question_id: 'q-why', answer: 'Growth' }])).toEqual({
      ok: false,
      error: 'Please answer: Eligible?',
    })
  })

  it('refuses answers outside the allowed values', () => {
    expect(
      checkAnswers(questions, [
        { question_id: 'q-why', answer: 'Growth' },
        { question_id: 'q-eligible', answer: 'maybe' },
      ]),
    ).toEqual({ ok: false, error: 'Please answer: Eligible?' })
    expect(
      checkAnswers(questions, [
        { question_id: 'q-why', answer: 'Growth' },
        { question_id: 'q-eligible', answer: 'no' },
        { question_id: 'q-notice', answer: 'Never' },
      ]),
    ).toEqual({ ok: false, error: 'Choose one of the options for: Notice' })
  })
})

describe('isShortCode', () => {
  it('accepts 2–6 letters or digits only — no wildcards', () => {
    expect(isShortCode('snow')).toBe(true)
    expect(isShortCode('A1')).toBe(true)
    expect(isShortCode('a%')).toBe(false)
    expect(isShortCode('AB_')).toBe(false)
    expect(isShortCode('TOOLONGX')).toBe(false)
  })
})

describe('RateLimiter peek / record', () => {
  it('peek never spends the budget; record spends it without deciding', () => {
    let now = 0
    const limiter = new RateLimiter({ max: 2, windowMs: 60_000, now: () => now })
    expect(limiter.peek('k')).toBe(true)
    expect(limiter.peek('k')).toBe(true)
    limiter.record('k')
    limiter.record('k')
    expect(limiter.peek('k')).toBe(false)
    now = 60_001
    expect(limiter.peek('k')).toBe(true)
  })
})

describe('serialised', () => {
  it('runs calls for the same key one after another and different keys concurrently', async () => {
    const order: string[] = []
    const run = (key: string, label: string, ms: number) =>
      serialised(key, async () => {
        order.push(`start ${label}`)
        await new Promise((r) => setTimeout(r, ms))
        order.push(`end ${label}`)
        return label
      })
    const results = await Promise.all([run('a', 'a1', 20), run('a', 'a2', 1), run('b', 'b1', 1)])
    expect(results).toEqual(['a1', 'a2', 'b1'])
    expect(order.indexOf('end a1')).toBeLessThan(order.indexOf('start a2'))
    expect(order.indexOf('end b1')).toBeLessThan(order.indexOf('end a1'))
  })

  it('releases the key when the call throws', async () => {
    await expect(serialised('c', async () => { throw new Error('boom') })).rejects.toThrow('boom')
    await expect(serialised('c', async () => 'ok')).resolves.toBe('ok')
  })
})

describe('publicCompany website', () => {
  const base = { id: 'c', name: 'Praedium', short_code: 'PRAE', brand: {} }
  it('passes http(s) links through and drops anything else — the page renders it as a link for anonymous visitors', () => {
    expect(publicCompany({ ...base, website: 'https://praedium.example' }, 'https://x.supabase.co').website).toBe('https://praedium.example')
    expect(publicCompany({ ...base, website: 'javascript:alert(1)' }, 'https://x.supabase.co').website).toBeNull()
    expect(publicCompany({ ...base, website: 'praedium.example' }, 'https://x.supabase.co').website).toBeNull()
  })
})

describe('multipartLimitMessage', () => {
  it('maps the multipart limit codes to the { error } contract and ignores other errors', () => {
    expect(multipartLimitMessage({ code: 'FST_REQ_FILE_TOO_LARGE' })).toMatch(/10 MB/)
    expect(multipartLimitMessage({ code: 'FST_FILES_LIMIT' })).toMatch(/one CV/)
    expect(multipartLimitMessage(new Error('boom'))).toBeNull()
  })
})

describe('publicPrivacyNotice (board card C4)', () => {
  it('prefers the company notice, then the holding one, as plain paragraphs', () => {
    const rows = [
      { company_id: null, subject: 'Privacy', body: 'Holding wording.' },
      { company_id: 'c1', subject: 'Your data at Hut4', body: 'First.\n\n Second. \n\n' },
    ]
    expect(publicPrivacyNotice(rows, 'c1')).toEqual({ title: 'Your data at Hut4', paragraphs: ['First.', 'Second.'] })
    expect(publicPrivacyNotice(rows, 'c2')).toEqual({ title: 'Privacy', paragraphs: ['Holding wording.'] })
  })

  it('is null when nobody has written one', () => {
    expect(publicPrivacyNotice([], 'c1')).toBeNull()
  })
})

describe('phoneKey (T6: the same phone is the same person)', () => {
  it('keeps the last eight digits, as app.phone_key does', () => {
    expect(phoneKey('+389 70 123 456')).toBe('70123456')
    expect(phoneKey('070/123-456')).toBe('70123456')
  })
  it('is null for a short or missing number', () => {
    expect(phoneKey('12345')).toBeNull()
    expect(phoneKey('')).toBeNull()
    expect(phoneKey(undefined)).toBeNull()
  })
})

describe('linkedinKey (HR, 26 Nov: the same LinkedIn profile is the same person)', () => {
  it('keys a profile link like the database does (app.linkedin_key)', () => {
    expect(linkedinKey('https://www.LinkedIn.com/in/Jamie-Taylor-123/?trk=x')).toBe('jamie-taylor-123')
    expect(linkedinKey('linkedin.com/in/jamie')).toBe('jamie')
  })
  it('has no key without a profile link', () => {
    expect(linkedinKey('')).toBeNull()
    expect(linkedinKey(null)).toBeNull()
    expect(linkedinKey('https://linkedin.com/company/hut4')).toBeNull()
  })
})

describe('applicationInput: LinkedIn', () => {
  const base = { name: 'Jamie Taylor', email: 'jamie@example.test', answers: '[]', consent: 'true' }
  it('is optional', () => {
    const r = applicationInput.safeParse(base)
    expect(r.success && r.data.linkedin).toBe('')
  })
  it('takes a profile link', () => {
    const r = applicationInput.safeParse({ ...base, linkedin: ' https://linkedin.com/in/jamie ' })
    expect(r.success && r.data.linkedin).toBe('https://linkedin.com/in/jamie')
  })
  it('refuses something that is not a profile link', () => {
    const r = applicationInput.safeParse({ ...base, linkedin: 'my profile' })
    expect(r.success ? '' : r.error.issues[0]?.message).toBe('Paste the link to your LinkedIn profile (linkedin.com/in/…).')
  })
})
