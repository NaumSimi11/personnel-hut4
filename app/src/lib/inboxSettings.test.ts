import { describe, expect, it } from 'vitest'
import { INBOXES, inboxFormProblem, savedNotice } from './inboxSettings'

describe('INBOXES (16 Dec: HR, IT and Marketing lists)', () => {
  it('has the three inboxes with HR’s wording', () => {
    expect(INBOXES.map((i) => i.column)).toEqual(['hr_notification_email', 'it_notification_email', 'marketing_notification_email'])
    expect(INBOXES[0].hint).toBe('One or more addresses, separated by commas. Everyone listed gets this company’s HR emails, as well as the HR owner.')
    expect(INBOXES[2].hint).toBe('One or more addresses, separated by commas. Everyone listed gets this company’s Marketing emails, as well as the Marketing owner.')
  })
})

describe('inboxFormProblem', () => {
  it('names the inbox and the address that is wrong', () => {
    expect(inboxFormProblem({ hr: 'hr@a.test', it: 'it@a.test; nope', marketing: '' })).toBe('IT inbox: “nope” is not an email address.')
  })
  it('accepts lists and empty fields', () => {
    expect(inboxFormProblem({ hr: 'a@a.test,\nb@a.test', it: '', marketing: '' })).toBeNull()
  })
})

describe('savedNotice', () => {
  it('says who gets what', () => {
    expect(savedNotice({ hr: 'a@a.test, b@a.test', it: null, marketing: 'm@a.test' })).toBe(
      'HR emails also go to a@a.test, b@a.test. IT emails go to the IT owner only. Marketing emails also go to m@a.test.',
    )
  })
})
