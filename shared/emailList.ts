/**
 * A company inbox is a list of addresses (16 Dec): HR asked for several
 * people on the HR, IT and Marketing emails. Typed separated by commas,
 * semicolons or new lines; stored comma-separated, trimmed, lower-cased,
 * each once. The database applies the same rules (migration 0150,
 * app.email_list); the form uses these to say which address is wrong, and
 * the mail service to send to every address.
 */
export const MAX_INBOX_ADDRESSES = 10

const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/

export function splitEmailList(raw: string | null | undefined): string[] {
  const items = (raw ?? '')
    .split(/[,;\s]+/)
    .map((s) => s.trim().toLowerCase())
    .filter(Boolean)
  return [...new Set(items)]
}

export function normaliseEmailList(raw: string | null | undefined): string | null {
  const items = splitEmailList(raw)
  return items.length ? items.join(', ') : null
}

/** What is wrong with the list, in a sentence for the form; null when it may be saved. */
export function emailListProblem(raw: string | null | undefined): string | null {
  const items = splitEmailList(raw)
  const bad = items.find((a) => !EMAIL.test(a))
  if (bad) return `“${bad}” is not an email address.`
  if (items.length > MAX_INBOX_ADDRESSES) {
    return `At most ${MAX_INBOX_ADDRESSES} addresses — this has ${items.length}.`
  }
  return null
}
