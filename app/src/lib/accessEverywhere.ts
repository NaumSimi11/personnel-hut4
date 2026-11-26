/**
 * Giving one person the same access in several companies at once (0134).
 * Access stays per company; this only saves the same role in each.
 */
export type CompanyOption = { id: string; name: string }

/** The companies where the viewer may manage access, sorted by name. */
export function manageableCompanies(companies: CompanyOption[], canManage: (companyId: string) => boolean): CompanyOption[] {
  return companies.filter((c) => canManage(c.id)).sort((a, b) => a.name.localeCompare(b.name))
}

/** What "Apply to all companies" is about to do, in one sentence. */
export function everywhereLine(companies: CompanyOption[], namesGeneralAdmin: boolean): string {
  const names = [...companies].map((c) => c.name).sort((a, b) => a.localeCompare(b)).join(', ')
  const count = `${companies.length} ${companies.length === 1 ? 'company' : 'companies'}`
  const named = namesGeneralAdmin ? ` They are also named ${companies.length === 1 ? 'its' : 'each one’s'} General Administrator.` : ''
  return `The same role and permissions will be saved in ${count}: ${names}.${named}`
}

/** Only an admin, giving the General Administrator role, may also name the person General Administrator. */
export function mayNameGeneralAdmin(isAdmin: boolean, roleName: string): boolean {
  return isAdmin && roleName === 'General Administrator'
}
