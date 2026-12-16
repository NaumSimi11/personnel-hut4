/**
 * What is missing for the app to work (plan 073, migration 0093). setup_gaps
 * returns, for the companies the viewer looks after, the workflow owners and
 * inboxes still unset; this turns that into the Overview banner's lines.
 * Only the roles that leave work with nobody make a line: a missing inbox is
 * informational (mail falls back to the owner's own address), so it is shown
 * under the inbox itself in the company's Settings, not on Overview.
 */

export type SetupGaps = {
  can_fix: boolean
  companies: { company_id: string; company_name: string; missing_roles: string[]; missing_inboxes: string[] }[]
}

export type GapLine = {
  key: 'it_owner' | 'general_admin'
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
  return roles.filter((l) => l.companies.length > 0)
}
