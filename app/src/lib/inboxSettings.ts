import { emailListProblem, normaliseEmailList } from '@shared/emailList'

/**
 * A company's HR, IT and Marketing inboxes (16 Dec, migration 0150): each a
 * list of addresses that gets those emails as well as the owner. The form
 * names the wrong address; the database normalises and checks the same way.
 */
export type InboxKey = 'hr' | 'it' | 'marketing'
export type InboxValues = Record<InboxKey, string>
export type SavedInboxes = Record<InboxKey, string | null>

type Inbox = {
  key: InboxKey
  column: 'hr_notification_email' | 'it_notification_email' | 'marketing_notification_email'
  label: string
  hint: string
}

const inbox = (key: InboxKey, column: Inbox['column'], label: string): Inbox => ({
  key,
  column,
  label,
  hint: `One or more addresses, separated by commas. Everyone listed gets this company’s ${label} emails, as well as the ${label} owner.`,
})

export const INBOXES: readonly Inbox[] = [
  inbox('hr', 'hr_notification_email', 'HR'),
  inbox('it', 'it_notification_email', 'IT'),
  inbox('marketing', 'marketing_notification_email', 'Marketing'),
]

/** The first thing wrong in the form, naming the inbox; null when it may be saved. */
export function inboxFormProblem(values: InboxValues): string | null {
  for (const i of INBOXES) {
    const problem = emailListProblem(values[i.key])
    if (problem) return `${i.label} inbox: ${problem}`
  }
  return null
}

export function normaliseInboxes(values: InboxValues): SavedInboxes {
  return { hr: normaliseEmailList(values.hr), it: normaliseEmailList(values.it), marketing: normaliseEmailList(values.marketing) }
}

export function savedNotice(saved: SavedInboxes): string {
  return INBOXES.map((i) => {
    const list = saved[i.key]
    return list ? `${i.label} emails also go to ${list}.` : `${i.label} emails go to the ${i.label} owner only.`
  }).join(' ')
}
