import { describe, expect, it } from 'vitest'
import {
  STAGE_VIEW_KEYS,
  currentOffer,
  keepSelected,
  nextInterview,
  rowNextAction,
  splitClosed,
  stageFromQuery,
  stageViews,
} from './candidateStages'

type Row = { id: string; stage_key: string; in_play: boolean }
const r = (id: string, stage_key: string, in_play = true): Row => ({ id, stage_key, in_play })

describe('stageFromQuery', () => {
  it('defaults to screening', () => {
    expect(stageFromQuery(undefined)).toBe('screening')
    expect(stageFromQuery(null)).toBe('screening')
    expect(stageFromQuery('')).toBe('screening')
  })
  it('accepts the four stages, first value of a repeated param', () => {
    for (const key of STAGE_VIEW_KEYS) expect(stageFromQuery(key)).toBe(key)
    expect(stageFromQuery(['offer', 'hired'])).toBe('offer')
  })
  it('falls back to screening on anything unknown', () => {
    expect(stageFromQuery('finished')).toBe('screening')
    expect(stageFromQuery('__proto__')).toBe('screening')
  })
})

describe('stageViews', () => {
  it('lists Screening · Interview · Offer · Hired with their counts', () => {
    expect(stageViews({ screening: 3, interview: 1 }, 2)).toEqual([
      { key: 'screening', label: 'Screening', count: 3 },
      { key: 'interview', label: 'Interview', count: 1 },
      { key: 'offer', label: 'Offer', count: 0 },
      { key: 'hired', label: 'Hired', count: 2 },
    ])
  })
})

describe('splitClosed', () => {
  it('keeps in-play rows active and puts the rest under closed, in order', () => {
    const rows = [r('a', 'screening'), r('b', 'screening', false), r('c', 'screening'), r('d', 'screening', false)]
    expect(splitClosed(rows)).toEqual({ active: [rows[0], rows[2]], closed: [rows[1], rows[3]] })
  })
  it('never counts a hire as closed', () => {
    const rows = [r('h', 'hired', false)]
    expect(splitClosed(rows)).toEqual({ active: rows, closed: [] })
  })
  it('does not change the list it was given', () => {
    const rows = [r('a', 'screening', false)]
    splitClosed(rows)
    expect(rows).toEqual([r('a', 'screening', false)])
  })
})

describe('keepSelected', () => {
  it('keeps only ids of active rows in the view', () => {
    const rows = [r('a', 'screening'), r('b', 'screening', false)]
    expect(keepSelected(['a', 'b', 'gone'], rows)).toEqual(['a'])
  })
})

describe('rowNextAction', () => {
  const row = { stage_key: 'interview', in_play: true, interviews: [] as { status: string }[], offers: [] as { status: string }[] }
  it('schedules when no interview, waits on a booked one, offers after a held one', () => {
    expect(rowNextAction(row, 'open')?.kind).toBe('schedule')
    expect(rowNextAction({ ...row, interviews: [{ status: 'scheduled' }] }, 'open')).toBeNull()
    expect(rowNextAction({ ...row, interviews: [{ status: 'completed' }] }, 'ready')?.kind).toBe('offer')
  })
  it('confirms only with an accepted offer', () => {
    const offer = { ...row, stage_key: 'offer' }
    expect(rowNextAction({ ...offer, offers: [{ status: 'extended' }] }, 'open')).toBeNull()
    expect(rowNextAction({ ...offer, offers: [{ status: 'superseded' }, { status: 'accepted' }] }, 'open')?.kind).toBe('confirm')
  })
  it('reads missing embeds as none and ignores unknown interview statuses', () => {
    expect(rowNextAction({ stage_key: 'interview', in_play: true, interviews: null, offers: null }, 'open')?.kind).toBe('schedule')
    expect(rowNextAction({ ...row, interviews: [{ status: 'weird' }] }, 'open')?.kind).toBe('schedule')
  })
  it('is null on a job that is not workable', () => {
    expect(rowNextAction({ ...row, stage_key: 'screening' }, 'on_hold')).toBeNull()
  })
})

describe('nextInterview', () => {
  it('is the earliest scheduled one, or null', () => {
    const list = [
      { status: 'completed', kind: 'hr', scheduled_at: '2026-01-01T09:00:00Z' },
      { status: 'scheduled', kind: 'technical', scheduled_at: '2026-12-03T09:00:00Z' },
      { status: 'scheduled', kind: 'hr', scheduled_at: '2026-12-02T09:00:00Z' },
    ]
    expect(nextInterview(list)).toEqual(list[2])
    expect(nextInterview([list[0]])).toBeNull()
    expect(nextInterview(null)).toBeNull()
  })
})

describe('currentOffer', () => {
  it('prefers an accepted offer, else the newest', () => {
    expect(currentOffer([{ status: 'declined', created_at: '2026-01-02' }, { status: 'accepted', created_at: '2026-01-01' }])?.status).toBe('accepted')
    expect(currentOffer([{ status: 'superseded', created_at: '2026-01-01' }, { status: 'extended', created_at: '2026-01-03' }])?.status).toBe('extended')
    expect(currentOffer([])).toBeNull()
    expect(currentOffer(null)).toBeNull()
  })
})
