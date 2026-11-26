import { describe, expect, it } from 'vitest'
import { everywhereLine, manageableCompanies, mayNameGeneralAdmin } from './accessEverywhere'

const companies = [
  { id: 'a', name: 'Hut4' },
  { id: 'b', name: 'Synami' },
  { id: 'c', name: 'Praedium' },
]

describe('manageableCompanies (0134)', () => {
  it('keeps only the companies where the viewer may manage access, by name', () => {
    const can = (id: string) => id !== 'b'
    expect(manageableCompanies(companies, can).map((c) => c.name)).toEqual(['Hut4', 'Praedium'])
  })
})

describe('everywhereLine', () => {
  it('names every company the role will be saved in', () => {
    expect(everywhereLine(companies, false)).toBe('The same role and permissions will be saved in 3 companies: Hut4, Praedium, Synami.')
  })
  it('says when the person is also named General Administrator', () => {
    expect(everywhereLine(companies.slice(0, 1), true)).toBe(
      'The same role and permissions will be saved in 1 company: Hut4. They are also named its General Administrator.',
    )
  })
})

describe('mayNameGeneralAdmin', () => {
  it('only for an admin giving the General Administrator role', () => {
    expect(mayNameGeneralAdmin(true, 'General Administrator')).toBe(true)
    expect(mayNameGeneralAdmin(false, 'General Administrator')).toBe(false)
    expect(mayNameGeneralAdmin(true, 'Recruiter')).toBe(false)
  })
})
