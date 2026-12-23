import { describe, expect, it } from 'vitest'
import { emailGroups, renderNotificationEmail, rowOutcomes } from './notificationEmails.js'

describe('renderNotificationEmail', () => {
  it('turns a notification row into a plain, escaped mail with a link into the app', () => {
    const mail = renderNotificationEmail(
      { title: 'Leave request from Ana <Ilievska>', body: 'Annual leave · 01 Mar → 05 Mar 2027 · 5 working days — "Ski & sun"', link: '/leave?tab=requests', kind: 'leave.requested' },
      'https://people.hut4.com/',
    )
    expect(mail.subject).toBe('Leave request from Ana <Ilievska>')
    expect(mail.html).toContain('Ana &lt;Ilievska&gt;')
    expect(mail.html).toContain('&quot;Ski &amp; sun&quot;')
    expect(mail.html).toContain('href="https://people.hut4.com/leave?tab=requests"')
    expect(mail.html).toContain('Open in PeopleOS')
  })
  it('keeps the paragraphs and lines of a multi-line body', () => {
    const mail = renderNotificationEmail({ title: 'Welcome', body: 'Dear Wel,\n\nWelcome.\nSee you soon,\nHR', link: null, kind: 'welcome.note' }, null)
    expect(mail.html).toContain('<p>Dear Wel,</p>')
    expect(mail.html).toContain('<p>Welcome.<br>See you soon,<br>HR</p>')
  })
  it('copes without a body or a link', () => {
    const mail = renderNotificationEmail({ title: 'Hi', body: null, link: null, kind: 'x' }, null)
    expect(mail.html).not.toContain('href')
    expect(mail.html).toContain('<p><strong>Hi</strong></p>')
  })
})

describe('emailGroups (2 Dec: one email per address and message; 16 Dec: an address list is several addresses)', () => {
  const row = (id: string, email_to: string | null, title = 'Did not start: X') => ({ id, kind: 'hire.did_not_start', title, body: 'b', link: '/x', email_to })
  const view = (groups: ReturnType<typeof emailGroups>) => groups.map((g) => [g.address, g.rows.map((r) => r.id)])
  it('the same message to the same address goes once, carrying every row it stands for', () => {
    const groups = emailGroups([row('1', 'hr@a.test'), row('2', 'HR@a.test'), row('3', 'hr@a.test'), row('4', 'me@a.test')])
    expect(view(groups)).toEqual([['hr@a.test', ['1', '2', '3']], ['me@a.test', ['4']]])
    expect(groups[0].first.id).toBe('1')
  })
  it("every address in a row's list gets the message, and a shared inbox still only once", () => {
    const groups = emailGroups([row('1', 'alex@a.test, hr@a.test, ana@a.test'), row('2', 'bo@a.test, hr@a.test, ana@a.test')])
    expect(view(groups)).toEqual([
      ['alex@a.test', ['1']],
      ['hr@a.test', ['1', '2']],
      ['ana@a.test', ['1', '2']],
      ['bo@a.test', ['2']],
    ])
  })
  it('a different title, body or link is a different email', () => {
    expect(emailGroups([row('1', 'hr@a.test', 'A'), row('2', 'hr@a.test', 'B')])).toHaveLength(2)
  })
  it('rows without an address are left out', () => {
    expect(emailGroups([row('1', null), row('2', ' ')])).toEqual([])
  })
})

describe('rowOutcomes', () => {
  const row = (id: string, email_to: string | null) => ({ id, kind: 'k', title: 't', body: null, link: null, email_to })
  it('a row is sent when every one of its addresses got it; one failure keeps it for the retry', () => {
    const rows = [row('1', 'a@a.test, hr@a.test'), row('2', 'b@a.test, hr@a.test'), row('3', 'c@a.test'), row('4', null)]
    const groups = emailGroups(rows)
    const failed = new Map([[groups.find((g) => g.address === 'b@a.test')!, 'Resend responded 500']])
    expect(rowOutcomes(rows, groups, failed)).toEqual({
      noAddress: ['4'],
      sent: ['1', '3'],
      failed: [{ id: '2', error: 'b@a.test: Resend responded 500' }],
    })
  })
})
