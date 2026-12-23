import { describe, expect, it } from 'vitest'
import {
  STAGE_VIEW_KEYS,
  currentOffer,
  keepSelected,
  nextInterview,
  offerLink,
  rowNextAction,
  rowStatusLabel,
  splitClosed,
  landingStage,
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
  it('an old ?tab=interviews link opens the Interview view; other old tabs keep the default', () => {
    expect(stageFromQuery(undefined, 'interviews')).toBe('interview')
    expect(stageFromQuery(undefined, ['interviews'])).toBe('interview')
    expect(stageFromQuery(undefined, 'applications')).toBe('screening')
    expect(stageFromQuery(undefined, 'board')).toBe('screening')
    expect(stageFromQuery(undefined, 'candidates')).toBe('screening')
  })
  it('an explicit ?stage= wins over the old tab', () => {
    expect(stageFromQuery('offer', 'interviews')).toBe('offer')
  })
})

describe('stageViews', () => {
  it('lists Screening · Interview · Offer · Hired with their counts', () => {
    expect(stageViews({ screening: 3, interview: 1 }, 2)).toEqual([
      { key: 'screening', label: 'Screening', count: 3, closed: 0 },
      { key: 'interview', label: 'Interview', count: 1, closed: 0 },
      { key: 'offer', label: 'Offer', count: 0, closed: 0 },
      { key: 'hired', label: 'Hired', count: 2, closed: 0 },
    ])
  })
  it('carries the closed count of each open stage', () => {
    expect(stageViews({}, 0, { offer: 1 }).map((v) => v.closed)).toEqual([0, 0, 1, 0])
  })
})

describe('landingStage', () => {
  it('opens the first stage with someone in play', () => {
    expect(landingStage(stageViews({ interview: 2, offer: 1 }, 0))).toBe('interview')
  })
  it('with no one in play, the first stage with closed candidates', () => {
    expect(landingStage(stageViews({}, 0, { offer: 1 }))).toBe('offer')
  })
  it('in play beats closed, and hires count', () => {
    expect(landingStage(stageViews({}, 1, { screening: 3 }))).toBe('hired')
  })
  it('an empty job stays on Screening', () => {
    expect(landingStage(stageViews({}, 0))).toBe('screening')
  })
})

describe('stageFromQuery with a landing stage', () => {
  it('uses the landing stage only when the link names none', () => {
    expect(stageFromQuery(undefined, 'candidates', 'offer')).toBe('offer')
    expect(stageFromQuery('screening', 'candidates', 'offer')).toBe('screening')
    expect(stageFromQuery(undefined, 'interviews', 'offer')).toBe('interview')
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

describe('offerLink', () => {
  const row = (offers: { status: string; created_at: string }[] | null, extra: Partial<{ stage_key: string; in_play: boolean }> = {}) => ({
    stage_key: 'offer',
    in_play: true,
    offers,
    ...extra,
  })
  const o = (status: string, created_at = '2026-11-01') => ({ status, created_at })
  const reviewer = { review: true, approve: false }
  const approver = { review: true, approve: true }

  it('is the primary step while the offer still needs this viewer', () => {
    expect(offerLink(row(null), 'open', reviewer)).toEqual({ primary: true })
    expect(offerLink(row([]), 'open', reviewer)).toEqual({ primary: true })
    for (const s of ['draft', 'approved', 'extended']) expect(offerLink(row([o(s)]), 'open', reviewer)).toEqual({ primary: true })
    expect(offerLink(row([o('in_approval')]), 'ready', approver)).toEqual({ primary: true })
  })
  it('is secondary when the next move is someone else\'s or there is none', () => {
    expect(offerLink(row([o('in_approval')]), 'open', reviewer)).toEqual({ primary: false })
    for (const s of ['declined', 'withdrawn']) expect(offerLink(row([o(s)]), 'open', approver)).toEqual({ primary: false })
    expect(offerLink(row([o('draft')]), 'open', { review: false, approve: false })).toEqual({ primary: false })
  })
  it('is secondary on a job that is not ready or open, or a row out of play', () => {
    for (const s of ['on_hold', 'closed', 'filled']) expect(offerLink(row([o('draft')]), s, approver)).toEqual({ primary: false })
    expect(offerLink(row([o('draft')]), 'draft', reviewer)).toEqual({ primary: true })
    expect(offerLink(row([o('draft')], { in_play: false }), 'open', approver)).toEqual({ primary: false })
  })
  it('is gone once the offer is accepted (Confirm hire is the step) and outside the Offer stage', () => {
    expect(offerLink(row([o('extended', '2026-11-02'), o('accepted')]), 'open', approver)).toBeNull()
    expect(offerLink(row([o('draft')], { stage_key: 'interview' }), 'open', approver)).toBeNull()
    expect(offerLink(row([o('accepted')], { stage_key: 'hired' }), 'open', approver)).toBeNull()
  })
  it('never sits beside another primary: the row next step and a primary link do not coexist', () => {
    for (const s of ['draft', 'in_approval', 'approved', 'extended', 'declined', 'withdrawn']) {
      const r = row([o(s)])
      const link = offerLink(r, 'open', approver)
      const next = rowNextAction({ ...r, interviews: [] }, 'open')
      expect(Boolean(next) && Boolean(link?.primary)).toBe(false)
    }
  })
})

describe('rowNextAction with scorecards (walkthrough, 16 Dec)', () => {
  it('a submitted scorecard is enough for Make offer', () => {
    const row = { stage_key: 'interview', in_play: true, interviews: [{ status: 'scheduled' }], offers: null, scorecards: [{ id: 's1' }] }
    expect(rowNextAction(row, 'open')?.kind).toBe('offer')
  })
})

describe('rowStatusLabel — the row chip after an interview is booked', () => {
  const fmt = (iso: string) => iso.slice(0, 10)
  it('says "Interview booked <date>" instead of "To schedule" once one is booked', () => {
    const interviews = [
      { status: 'scheduled', scheduled_at: '2026-12-20T09:00:00Z' },
      { status: 'scheduled', scheduled_at: '2026-12-18T09:00:00Z' },
    ]
    expect(rowStatusLabel('interview_to_schedule', 'To schedule', interviews, fmt)).toBe('Interview booked 2026-12-18')
  })
  it('keeps "To schedule" when nothing is booked, and every other status as it is', () => {
    expect(rowStatusLabel('interview_to_schedule', 'To schedule', [{ status: 'cancelled', scheduled_at: '2026-12-18T09:00:00Z' }], fmt)).toBe('To schedule')
    expect(rowStatusLabel('interview_hr', 'HR interview', [{ status: 'scheduled', scheduled_at: '2026-12-18T09:00:00Z' }], fmt)).toBe('HR interview')
    expect(rowStatusLabel(null, null, null, fmt)).toBeNull()
  })
})
