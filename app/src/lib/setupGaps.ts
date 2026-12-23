/**
 * What is missing for the app to work (plan 073, migration 0093). setup_gaps
 * returns, for the companies the viewer looks after, the workflow owners and
 * inboxes still unset; this turns that into the Overview banner's lines.
 * Only what leaves work or mail with nobody makes a line. An inbox is
 * optional when the role has an owner (16 Dec, 0150): setup_gaps names an
 * inbox only where there is neither, and the banner says nobody gets those
 * emails. IT is said once — "No IT person" already covers that company.
 */

export type SetupGaps = {
  can_fix: boolean
  companies: { company_id: string; company_name: string; missing_roles: string[]; missing_inboxes: string[] }[]
}

export type GapLine = {
  key: 'it_owner' | 'general_admin' | 'inbox_it' | 'inbox_hr' | 'inbox_marketing'
  /** Work goes to nobody: every line the banner keeps is a strong one. */
  strong: boolean
  title: string
  consequence: string
  companies: { id: string; name: string; detail: string | null }[]
}

const ROLE_LINES = [
  { key: 'it_owner', title: 'No IT person', consequence: 'Onboarding IT lines and new IT requests reach nobody.' },
  { key: 'general_admin', title: 'No General Administrator', consequence: 'Nobody is told of new hires or blocked IT requests.' },
] as const

const INBOX_LINES = [
  { inbox: 'it', key: 'inbox_it', title: 'Nobody gets IT emails', consequence: 'Set an IT owner or an IT inbox under Settings.', coveredBy: 'it_owner' },
  { inbox: 'hr', key: 'inbox_hr', title: 'Nobody gets HR emails', consequence: 'Set an HR owner or an HR inbox under Settings.', coveredBy: null },
  { inbox: 'marketing', key: 'inbox_marketing', title: 'Nobody gets Marketing emails', consequence: 'Set a Marketing owner or a Marketing inbox under Settings.', coveredBy: null },
] as const

export function gapLines(gaps: SetupGaps): GapLine[] {
  const roles: GapLine[] = ROLE_LINES.map((r) => ({
    key: r.key,
    strong: true,
    title: r.title,
    consequence: r.consequence,
    companies: gaps.companies
      .filter((c) => c.missing_roles.includes(r.key))
      .map((c) => ({ id: c.company_id, name: c.company_name, detail: null })),
  }))
  const inboxes: GapLine[] = INBOX_LINES.map((r) => ({
    key: r.key,
    strong: true,
    title: r.title,
    consequence: r.consequence,
    companies: gaps.companies
      .filter((c) => c.missing_inboxes.includes(r.inbox) && !(r.coveredBy && c.missing_roles.includes(r.coveredBy)))
      .map((c) => ({ id: c.company_id, name: c.company_name, detail: null })),
  }))
  return [...roles, ...inboxes].filter((l) => l.companies.length > 0)
}
