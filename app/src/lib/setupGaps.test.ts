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
    const lines = gapLines(gaps([co('Snowball', ['general_admin'], []), co('Hut4', [], [])]))
    expect(lines.map((l) => l.key)).toEqual(['general_admin'])
    expect(lines[0].consequence).toBe('Nobody is told of new hires or blocked IT requests.')
    expect(lines[0].companies).toEqual([{ id: 'snowball', name: 'Snowball', detail: null }])
  })

  it('an inbox is no line where an owner or the inbox gets those emails', () => {
    expect(gapLines(gaps([co('Hut4', [], [])]))).toEqual([])
    const both = gapLines(gaps([co('Snowball', ['it_owner', 'general_admin'], [])]))
    expect(both.map((l) => l.key)).toEqual(['it_owner', 'general_admin'])
    expect(both.every((l) => l.strong)).toBe(true)
  })

  it('names the companies where nobody gets HR or Marketing emails (16 Dec), after the roles', () => {
    const lines = gapLines(gaps([co('Snowball', ['general_admin'], ['hr', 'marketing']), co('Synami', [], ['marketing'])]))
    expect(lines.map((l) => l.key)).toEqual(['general_admin', 'inbox_hr', 'inbox_marketing'])
    expect(lines[1]).toEqual({
      key: 'inbox_hr',
      strong: true,
      title: 'Nobody gets HR emails',
      consequence: 'Set an HR owner or an HR inbox under Settings.',
      companies: [{ id: 'snowball', name: 'Snowball', detail: null }],
    })
    expect(lines[2].title).toBe('Nobody gets Marketing emails')
    expect(lines[2].consequence).toBe('Set a Marketing owner or a Marketing inbox under Settings.')
    expect(lines[2].companies.map((c) => c.name)).toEqual(['Snowball', 'Synami'])
  })

  it('says nothing twice: a company already without an IT person gets no IT inbox line', () => {
    const lines = gapLines(gaps([co('Snowball', ['it_owner'], ['it'])]))
    expect(lines.map((l) => l.key)).toEqual(['it_owner'])
  })
})
