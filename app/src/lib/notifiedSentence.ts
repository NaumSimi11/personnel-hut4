/**
 * Who an action told, in one sentence (2 Dec). The send step used to answer
 * with a count of the whole mail queue ("5 emails sent"), which mixed in
 * other people's waiting mail; now it names who was told about this item and
 * where their email went. People sharing one address are named together.
 */
export type Notified = { name: string; email_to: string | null; email_status: string }

const joinNames = (names: string[]): string =>
  names.length <= 1 ? (names[0] ?? '') : `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`

function where(email: string | null, status: string): string {
  if (!email) return 'in the app; no email address'
  return status === 'pending' ? `email to ${email}, still queued` : `email to ${email}`
}

export function notifiedSentence(notified: ReadonlyArray<Notified>): string {
  const groups = new Map<string, { names: string[]; email: string | null; status: string }>()
  notified.forEach((n) => {
    const key = n.email_to ? n.email_to.trim().toLowerCase() : `none:${n.name}`
    const group = groups.get(key) ?? { names: [], email: n.email_to, status: n.email_status }
    if (!group.names.includes(n.name)) group.names.push(n.name)
    groups.set(key, group)
  })
  if (!groups.size) return 'Nobody else needed telling.'
  return `Notified ${[...groups.values()].map((g) => `${joinNames(g.names)} (${where(g.email, g.status)})`).join(', ')}.`
}
