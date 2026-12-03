import { describe, expect, it } from 'vitest'
import { emailGroups, renderNotificationEmail } from './notificationEmails.js'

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

describe('emailGroups (2 Dec: one email per address and message)', () => {
  const row = (id: string, email_to: string | null, title = 'Did not start: X') => ({ id, kind: 'hire.did_not_start', title, body: 'b', link: '/x', email_to })
  it('the same message to the same address goes once, carrying every row it stands for', () => {
    const groups = emailGroups([row('1', 'hr@a.test'), row('2', 'HR@a.test'), row('3', 'hr@a.test'), row('4', 'me@a.test')])
    expect(groups.map((g) => g.rows.map((r) => r.id))).toEqual([['1', '2', '3'], ['4']])
    expect(groups[0].first.id).toBe('1')
  })
  it('a different title, body or link is a different email', () => {
    expect(emailGroups([row('1', 'hr@a.test', 'A'), row('2', 'hr@a.test', 'B')])).toHaveLength(2)
  })
  it('rows without an address are never grouped together', () => {
    expect(emailGroups([row('1', null), row('2', null)])).toHaveLength(2)
  })
})
