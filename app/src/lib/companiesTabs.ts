/**
 * The Companies page's two tabs: Active (today's view) and Archived — the
 * companies closed with archive_company (0026), each still opening its
 * read-only profile. The tab is on the URL (?tab=archived), like other pages.
 */

export type CompaniesTab = 'active' | 'archived'

export function companiesTabFrom(raw: unknown): CompaniesTab {
  const id = Array.isArray(raw) ? raw[0] : raw
  return id === 'archived' ? 'archived' : 'active'
}

/** Live companies in the order given; archived ones newest first. */
export function splitCompanies<T extends { archived_at: string | null }>(rows: readonly T[]): { active: T[]; archived: T[] } {
  return {
    active: rows.filter((c) => c.archived_at === null),
    archived: rows
      .filter((c) => c.archived_at !== null)
      .slice()
      .sort((a, b) => (b.archived_at ?? '').localeCompare(a.archived_at ?? '')),
  }
}

export function archivedOnLabel(iso: string): string {
  const day = new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' })
  return `Archived on ${day}`
}
