import { describe, expect, it } from 'vitest'
import { gapLines, type SetupGaps } from './setupGaps'

const gaps = (companies: SetupGaps['companies'], can_fix = true): SetupGaps => ({ can_fix, companies })
const co = (name: string, roles: string[], inboxes: string[]) => ({
  company_id: name.toLowerCase(),
  company_name: name,
  missing_roles: roles,
  missing_inboxes: inboxes,
})

describe('gapLines', () => {
  it('is empty when nothing is missing', () => {
    expect(gapLines(gaps([]))).toEqual([])
  })

  it('puts the IT owner first, naming every company without one and what breaks', () => {
    const [it] = gapLines(gaps([co('Snowball', ['it_owner', 'general_admin'], []), co('Synami', ['it_owner'], [])]))
    expect(it).toEqual({
      key: 'it_owner',
      strong: true,
      title: 'No IT person',
      consequence: 'Onboarding IT lines and new IT requests reach nobody.',
      companies: [
        { id: 'snowball', name: 'Snowball', detail: null },
        { id: 'synami', name: 'Synami', detail: null },
      ],
    })
  })

  it('follows with the General Administrator', () => {
    const lines = gapLines(gaps([co('Snowball', ['general_admin'], ['it', 'hr']), co('Hut4', [], ['hr'])]))
    expect(lines.map((l) => l.key)).toEqual(['general_admin'])
    expect(lines[0].consequence).toBe('Nobody is told of new hires or blocked IT requests.')
    expect(lines[0].companies).toEqual([{ id: 'snowball', name: 'Snowball', detail: null }])
  })

  it('keeps only the lines where work reaches nobody: a missing inbox is no line of its own', () => {
    const lines = gapLines(gaps([co('Hut4', [], ['it', 'hr']), co('Synami', [], ['hr'])]))
    expect(lines).toEqual([])
    const both = gapLines(gaps([co('Snowball', ['it_owner', 'general_admin'], ['it', 'hr'])]))
    expect(both.map((l) => l.key)).toEqual(['it_owner', 'general_admin'])
    expect(both.every((l) => l.strong)).toBe(true)
  })
})
