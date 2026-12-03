import { describe, expect, it } from 'vitest'
import { notifiedSentence } from './notifiedSentence'

describe('notifiedSentence (2 Dec: name who was told, not the whole queue)', () => {
  it('names each person and where their email went', () => {
    expect(notifiedSentence([{ name: 'Olivera Gegovska', email_to: 'ivana.frost@hut4.com', email_status: 'sent' }])).toBe(
      'Notified Olivera Gegovska (email to ivana.frost@hut4.com).',
    )
  })
  it('one shared address is said once for everyone it served', () => {
    expect(
      notifiedSentence([
        { name: 'A', email_to: 'hr@x.test', email_status: 'sent' },
        { name: 'B', email_to: 'HR@x.test', email_status: 'sent' },
        { name: 'C', email_to: 'c@x.test', email_status: 'sent' },
      ]),
    ).toBe('Notified A and B (email to hr@x.test), C (email to c@x.test).')
  })
  it('says when someone is told only in the app, or the email is still waiting', () => {
    expect(notifiedSentence([{ name: 'A', email_to: null, email_status: 'skipped' }])).toBe('Notified A (in the app; no email address).')
    expect(notifiedSentence([{ name: 'A', email_to: 'a@x.test', email_status: 'pending' }])).toBe('Notified A (email to a@x.test, still queued).')
  })
  it('the same person twice is named once, and nobody is said plainly', () => {
    expect(notifiedSentence([{ name: 'A', email_to: 'a@x.test', email_status: 'sent' }, { name: 'A', email_to: 'a@x.test', email_status: 'sent' }])).toBe(
      'Notified A (email to a@x.test).',
    )
    expect(notifiedSentence([])).toBe('Nobody else needed telling.')
  })
})
