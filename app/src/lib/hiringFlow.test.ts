import { describe, expect, it } from 'vitest'
import type { SubStatusRow } from './hiringLabels'
import { JOB_TABS, legacyTab, manualJobStatusOptions, nextAction, stageStatusOptions } from './hiringFlow'

const row = (key: string, stage_key: string, sort_order: number, extra: Partial<SubStatusRow> = {}): SubStatusRow =>
  ({ key, label: key.toUpperCase(), stage_key, outcome: 'open', sort_order, archived_at: null, ...extra }) as SubStatusRow

const base = { in_play: true, jobStatus: 'open', interviews: [] as { status: 'scheduled' | 'completed' | 'cancelled' }[], offerAccepted: false }

describe('JOB_TABS', () => {
  it('lists the four tabs in order', () => {
    expect(JOB_TABS.map((t) => t.label)).toEqual(['Overview', 'Setup', 'Candidates', 'Activity'])
  })
})

describe('legacyTab maps old ids', () => {
  it('maps old tab ids onto the four', () => {
    for (const id of ['board', 'applications', 'interviews']) expect(legacyTab(id)).toBe('candidates')
    for (const id of ['description', 'channels', 'promotion']) expect(legacyTab(id)).toBe('setup')
    expect(legacyTab(undefined)).toBe('overview')
    expect(legacyTab('nonsense')).toBe('overview')
    expect(legacyTab('activity')).toBe('activity')
  })
})

describe('nextAction', () => {
  it('invites from screening', () => {
    expect(nextAction({ ...base, stage_key: 'screening' })).toEqual({ kind: 'invite', label: 'Invite to interview' })
  })
  it('schedules when no interview stands', () => {
    const want = { kind: 'schedule', label: 'Schedule interview' }
    expect(nextAction({ ...base, stage_key: 'interview' })).toEqual(want)
    expect(nextAction({ ...base, stage_key: 'interview', interviews: [{ status: 'cancelled' }] })).toEqual(want)
  })
  it('waits for a scheduled interview to be held', () => {
    expect(nextAction({ ...base, stage_key: 'interview', interviews: [{ status: 'scheduled' }] })).toBeNull()
  })
  it('offers once an interview was held', () => {
    expect(nextAction({ ...base, stage_key: 'interview', interviews: [{ status: 'completed' }] })).toEqual({
      kind: 'offer',
      label: 'Make offer',
    })
  })
  it('confirms the hire only after the offer is accepted', () => {
    expect(nextAction({ ...base, stage_key: 'offer' })).toBeNull()
    expect(nextAction({ ...base, stage_key: 'offer', offerAccepted: true })).toEqual({ kind: 'confirm', label: 'Confirm hire' })
  })
  it('has nothing after hired or when not in play', () => {
    expect(nextAction({ ...base, stage_key: 'hired' })).toBeNull()
    expect(nextAction({ ...base, stage_key: 'screening', in_play: false })).toBeNull()
  })
})

describe('nextAction on a job not open', () => {
  it('is null for every stage', () => {
    for (const jobStatus of ['on_hold', 'closed'])
      for (const stage_key of ['screening', 'interview', 'offer', 'hired'])
        expect(nextAction({ ...base, jobStatus, stage_key, offerAccepted: true, interviews: [{ status: 'completed' }] })).toBeNull()
  })
})

describe('nextAction interview without held interview', () => {
  it('never offers on scheduled + cancelled', () => {
    const a = nextAction({ ...base, stage_key: 'interview', interviews: [{ status: 'scheduled' }, { status: 'cancelled' }] })
    expect(a).toBeNull()
  })
})

describe('stageStatusOptions', () => {
  const rows = [
    row('b', 'screening', 2),
    row('a', 'screening', 1),
    row('unqualified', 'screening', 3, { outcome: 'rejected' }),
    row('x', 'interview', 1),
  ]
  it('returns only that stage, in sort order, without rejections', () => {
    expect(stageStatusOptions(rows, 'screening')).toEqual([
      { key: 'a', label: 'A' },
      { key: 'b', label: 'B' },
    ])
  })
  it('skips retired statuses', () => {
    expect(stageStatusOptions([...rows, row('old', 'screening', 0, { archived_at: '2026-01-01' })], 'screening').map((o) => o.key)).toEqual(['a', 'b'])
  })
  it('is empty for a stage with none', () => {
    expect(stageStatusOptions(rows, 'offer')).toEqual([])
  })
})

describe('manualJobStatusOptions', () => {
  const view = (s: string) => manualJobStatusOptions(s).map((o) => [o.to, o.label, o.needsApproval])
  it('open', () => {
    expect(view('open')).toEqual([
      ['on_hold', 'On hold', false],
      ['closed', 'Closed', false],
      ['ready', 'Back to Ready', true],
      ['draft', 'Back to Draft', true],
    ])
  })
  it('on_hold', () => {
    expect(view('on_hold')).toEqual([
      ['open', 'Reopen', false],
      ['closed', 'Closed', false],
      ['ready', 'Back to Ready', true],
      ['draft', 'Back to Draft', true],
    ])
  })
  it('closed and filled', () => {
    const want = [
      ['open', 'Reopen', false],
      ['ready', 'Back to Ready', true],
      ['draft', 'Back to Draft', true],
    ]
    expect(view('closed')).toEqual(want)
    expect(view('filled')).toEqual(want)
  })
  it('ready goes back to draft directly; draft has nothing', () => {
    expect(view('ready')).toEqual([['draft', 'Back to Draft', false]])
    expect(view('draft')).toEqual([])
  })
})
