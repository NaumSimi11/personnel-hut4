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

/**
 * One email per address and message (2 Dec). Several people's HR notices can
 * share one mailbox (the company's HR address), and the same message used to
 * arrive there once per person. Rows with the same address (any case), title,
 * body and link travel as one email; every row it stands for is marked sent.
 * Rows without an address stay alone: they are skipped one by one.
 */
export function emailGroups<T extends GroupableRow>(rows: ReadonlyArray<T>): { first: T; rows: T[] }[] {
  const groups = new Map<string, { first: T; rows: T[] }>()
  rows.forEach((r) => {
    const key = r.email_to ? JSON.stringify([r.email_to.trim().toLowerCase(), r.title, r.body, r.link]) : `alone:${r.id}`
    const group = groups.get(key)
    if (group) group.rows.push(r)
    else groups.set(key, { first: r, rows: [r] })
  })
  return [...groups.values()]
}
