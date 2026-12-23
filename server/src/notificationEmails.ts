import { splitEmailList } from '../../shared/emailList.js'

/**
 * The mail for one notification row: the title is the subject, the body a
 * paragraph, the link a button into the app. Plain on purpose — the row
 * already says everything the person needs.
 */
export type NotificationLike = { title: string; body: string | null; link: string | null; kind: string }

function escapeHtml(value: string): string {
  return value.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c] as string)
}

export function renderNotificationEmail(n: NotificationLike, appBaseUrl: string | null | undefined): { subject: string; html: string } {
  const base = appBaseUrl?.replace(/\/+$/, '')
  const href = base && n.link ? `${base}${n.link.startsWith('/') ? '' : '/'}${n.link}` : null
  return {
    subject: n.title,
    html: [
      `<p><strong>${escapeHtml(n.title)}</strong></p>`,
      // A multi-line body (the welcome note, plan 050) keeps its paragraphs and lines.
      ...(n.body ? n.body.split(/\n{2,}/).map((para) => `<p>${escapeHtml(para).replace(/\n/g, '<br>')}</p>`) : []),
      href ? `<p><a href="${escapeHtml(href)}">Open in PeopleOS</a></p>` : '',
      `<p style="color:#6b7a72;font-size:12px">You receive this because it concerns you in PeopleOS.</p>`,
    ]
      .filter(Boolean)
      .join('\n'),
  }
}

export type GroupableRow = NotificationLike & { id: string; email_to: string | null }

export type EmailGroup<T> = { address: string; first: T; rows: T[] }

/**
 * One email per address and message (2 Dec). Several people's HR notices can
 * share one mailbox (the company's HR inbox), and the same message used to
 * arrive there once per person. A row's email_to is a list since 16 Dec (the
 * person's own address and the company inboxes): every address in it gets
 * the message, and rows with the same address (any case), title, body and
 * link travel as one email. Rows without an address are left out.
 */
export function emailGroups<T extends GroupableRow>(rows: ReadonlyArray<T>): EmailGroup<T>[] {
  const groups = new Map<string, EmailGroup<T>>()
  rows.forEach((r) => {
    splitEmailList(r.email_to).forEach((address) => {
      const key = JSON.stringify([address, r.title, r.body, r.link])
      const group = groups.get(key)
      if (group) group.rows.push(r)
      else groups.set(key, { address, first: r, rows: [r] })
    })
  })
  return [...groups.values()]
}

/**
 * What to record on each row once the emails went: sent when every address of
 * the row got it; otherwise it stays for the retry with the failed addresses
 * named (Resend's idempotency key keeps the addresses that did get it from a
 * second copy). Rows without an address are skipped.
 */
export function rowOutcomes<T extends GroupableRow>(
  rows: ReadonlyArray<T>,
  groups: ReadonlyArray<EmailGroup<T>>,
  failed: ReadonlyMap<EmailGroup<T>, string>,
): { noAddress: string[]; sent: string[]; failed: { id: string; error: string }[] } {
  const errors = new Map<string, string[]>()
  failed.forEach((error, group) => {
    group.rows.forEach((r) => errors.set(r.id, [...(errors.get(r.id) ?? []), `${group.address}: ${error}`]))
  })
  const withAddress = rows.filter((r) => splitEmailList(r.email_to).length > 0)
  return {
    noAddress: rows.filter((r) => splitEmailList(r.email_to).length === 0).map((r) => r.id),
    sent: withAddress.filter((r) => !errors.has(r.id)).map((r) => r.id),
    failed: withAddress.filter((r) => errors.has(r.id)).map((r) => ({ id: r.id, error: (errors.get(r.id) ?? []).join('; ') })),
  }
}
