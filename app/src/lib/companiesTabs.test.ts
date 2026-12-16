import { describe, expect, it } from 'vitest'
import { archivedOnLabel, companiesTabFrom, splitCompanies } from './companiesTabs'

describe('companiesTabFrom', () => {
  it('opens Active unless the link asks for Archived', () => {
    expect(companiesTabFrom(undefined)).toBe('active')
    expect(companiesTabFrom('nonsense')).toBe('active')
    expect(companiesTabFrom('archived')).toBe('archived')
    expect(companiesTabFrom(['archived', 'active'])).toBe('archived')
  })
})

describe('splitCompanies', () => {
  it('puts live companies under Active and archived ones, newest first, under Archived', () => {
    const rows = [
      { id: 'a', archived_at: null },
      { id: 'old', archived_at: '2025-01-10T09:00:00Z' },
      { id: 'b', archived_at: null },
      { id: 'new', archived_at: '2026-06-02T09:00:00Z' },
    ]
    const { active, archived } = splitCompanies(rows)
    expect(active.map((c) => c.id)).toEqual(['a', 'b'])
    expect(archived.map((c) => c.id)).toEqual(['new', 'old'])
  })

  it('answers two empty lists for none', () => {
    expect(splitCompanies([])).toEqual({ active: [], archived: [] })
  })
})

describe('archivedOnLabel', () => {
  it('reads like the rest of the app', () => {
    expect(archivedOnLabel('2026-03-03T10:15:00Z')).toBe('Archived on 3 Mar 2026')
  })
})
