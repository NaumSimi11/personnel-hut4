import { describe, expect, it } from 'vitest'
import type { SubStatusRow } from './hiringLabels'
import {
  JOB_TABS,
  draftJobStep,
  jobBackWaiting,
  jobStateBadge,
  legacyTab,
  liveChannelOnReadyJob,
  makeReadyOffered,
  manualJobStatusOptions,
  nextAction,
  nextSkipStatuses,
  optionalStagesEditable,
  readyAfterDescriptionSave,
  setupProgress,
  reopenedRequestNotice,
  stageStatusOptions,
} from './hiringFlow'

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

describe('nextAction on a ready job', () => {
  it('offers the same steps as on an open job (Ready is live)', () => {
    expect(nextAction({ ...base, jobStatus: 'ready', stage_key: 'screening' })).toEqual({ kind: 'invite', label: 'Invite to interview' })
    expect(nextAction({ ...base, jobStatus: 'ready', stage_key: 'interview' })).toEqual({ kind: 'schedule', label: 'Schedule interview' })
    expect(nextAction({ ...base, jobStatus: 'ready', stage_key: 'offer', offerAccepted: true })).toEqual({ kind: 'confirm', label: 'Confirm hire' })
  })
})

describe('nextAction on a draft job (HR, 16 Dec)', () => {
  it('offers the same steps as on an open job: working a candidate never waits on the job being published', () => {
    expect(nextAction({ ...base, jobStatus: 'draft', stage_key: 'screening' })).toEqual({ kind: 'invite', label: 'Invite to interview' })
    expect(nextAction({ ...base, jobStatus: 'draft', stage_key: 'interview' })).toEqual({ kind: 'schedule', label: 'Schedule interview' })
    expect(nextAction({ ...base, jobStatus: 'draft', stage_key: 'offer', offerAccepted: true })).toEqual({ kind: 'confirm', label: 'Confirm hire' })
  })
})

describe('nextAction on a job not workable', () => {
  it('is null for every stage', () => {
    for (const jobStatus of ['on_hold', 'closed', 'filled'])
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
  it("leaves out the statuses this job skips (its optional stages switched off)", () => {
    expect(stageStatusOptions(rows, 'screening', ['a']).map((o) => o.key)).toEqual(['b'])
    expect(stageStatusOptions(rows, 'screening', []).map((o) => o.key)).toEqual(['a', 'b'])
  })
})

describe('jobBackWaiting', () => {
  it('names where the job is waiting to go', () => {
    expect(jobBackWaiting('draft')).toBe('Waiting for approval: back to Draft')
    expect(jobBackWaiting('ready')).toBe('Waiting for approval: back to Ready')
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

describe('setupProgress', () => {
  const blank = { hiring_manager_id: null, description: null }
  const live = { channel_key: 'careers', status: 'live', published_revision: 1 }
  const states = (p: ReturnType<typeof setupProgress>) => p.map((s) => [s.number, s.id, s.state])

  it('lists the four steps in order, nothing done on a fresh job', () => {
    expect(states(setupProgress(blank, [], []))).toEqual([
      [1, 'team', 'todo'],
      [2, 'description', 'todo'],
      [3, 'channels', 'todo'],
      [4, 'promotion', 'optional'],
    ])
    expect(setupProgress(blank, [], []).map((s) => s.label)).toEqual(['Team', 'Description', 'Channels', 'Promotion'])
  })

  it('ticks team once a hiring manager is named', () => {
    expect(setupProgress({ ...blank, hiring_manager_id: 'p1' }, [], [])[0].state).toBe('done')
  })

  it('ticks description only when a non-blank one is saved', () => {
    expect(setupProgress({ ...blank, description: '   ' }, [], [])[1].state).toBe('todo')
    expect(setupProgress({ ...blank, description: 'Own the schedule.' }, [], [])[1].state).toBe('done')
  })

  it('ticks channels only when one is published', () => {
    const draftRow = { channel_key: 'careers', status: 'not_selected', published_revision: null }
    expect(setupProgress(blank, [draftRow], [])[2].state).toBe('todo')
    expect(setupProgress(blank, [draftRow, live], [])[2].state).toBe('done')
  })

  it('promotion is optional and never blocks; ticked by any promotion not cancelled', () => {
    expect(setupProgress(blank, [], [{ status: 'cancelled' }])[3].state).toBe('optional')
    expect(setupProgress(blank, [], [{ status: 'requested' }])[3].state).toBe('done')
    expect(setupProgress(blank, [], []).every((s) => s.id !== 'promotion' || s.optional)).toBe(true)
  })
})

describe('readyAfterDescriptionSave', () => {
  it('moves a draft job to Ready once a non-blank description is saved', () => {
    expect(readyAfterDescriptionSave('draft', 'Own the schedule.')).toBe(true)
  })
  it('leaves a draft with a blank description alone', () => {
    expect(readyAfterDescriptionSave('draft', '   ')).toBe(false)
  })
  it('never moves a job that is past draft', () => {
    for (const s of ['ready', 'open', 'on_hold', 'filled', 'closed']) expect(readyAfterDescriptionSave(s, 'Text')).toBe(false)
  })
})

describe('makeReadyOffered', () => {
  it('offers Make the job Ready for a draft whose saved description is not blank', () => {
    expect(makeReadyOffered({ status: 'draft', description: 'Own the schedule.' })).toBe(true)
  })
  it('not for a draft with no description, or a blank one', () => {
    expect(makeReadyOffered({ status: 'draft', description: null })).toBe(false)
    expect(makeReadyOffered({ status: 'draft', description: ' \n ' })).toBe(false)
  })
  it('not for a job past draft', () => {
    for (const s of ['ready', 'open', 'on_hold', 'filled', 'closed']) expect(makeReadyOffered({ status: s, description: 'Text' })).toBe(false)
  })
})

describe('liveChannelOnReadyJob', () => {
  const live = { channel_key: 'site', status: 'live', published_revision: 1 }
  const draft = { channel_key: 'board', status: 'draft', published_revision: null }
  it('speaks up when a Ready job still has a live channel', () => {
    expect(liveChannelOnReadyJob('ready', [draft, live])).toBe('A channel is still live — republish it in Setup to reopen the job.')
  })
  it('is quiet otherwise', () => {
    expect(liveChannelOnReadyJob('ready', [draft])).toBeNull()
    expect(liveChannelOnReadyJob('ready', [])).toBeNull()
    for (const s of ['draft', 'open', 'on_hold', 'closed']) expect(liveChannelOnReadyJob(s, [live])).toBeNull()
  })
})

describe('optional stages', () => {
  it('switching a stage off adds it to the skip list once; on removes it', () => {
    expect(nextSkipStatuses([], 'interview_hr', false)).toEqual(['interview_hr'])
    expect(nextSkipStatuses(['interview_hr'], 'interview_hr', false)).toEqual(['interview_hr'])
    expect(nextSkipStatuses(['interview_hr', 'interview_task'], 'interview_hr', true)).toEqual(['interview_task'])
  })
  it('does not change the list it was given', () => {
    const skip = ['interview_hr']
    nextSkipStatuses(skip, 'interview_task', false)
    expect(skip).toEqual(['interview_hr'])
  })
  it('can be edited only by an editor, before the job opens', () => {
    expect(optionalStagesEditable(true, 'draft')).toBe(true)
    expect(optionalStagesEditable(true, 'ready')).toBe(true)
    expect(optionalStagesEditable(true, 'open')).toBe(false)
    expect(optionalStagesEditable(false, 'draft')).toBe(false)
  })
})

describe('nextAction — a submitted scorecard unlocks the offer (walkthrough, 16 Dec)', () => {
  const at = { stage_key: 'interview', in_play: true, jobStatus: 'open', offerAccepted: false } as const
  it('offers Make offer once a scorecard is in, even while the interview is still marked booked', () => {
    expect(nextAction({ ...at, interviews: [{ status: 'scheduled' }], scorecards: 1 })).toEqual({ kind: 'offer', label: 'Make offer' })
  })
  it('without a scorecard or a held interview a booked interview still waits', () => {
    expect(nextAction({ ...at, interviews: [{ status: 'scheduled' }], scorecards: 0 })).toBeNull()
  })
})

describe('draftJobStep', () => {
  it('is nothing for a job past draft', () => {
    for (const status of ['ready', 'open', 'on_hold', 'closed', 'filled'])
      expect(draftJobStep({ status, description: 'Own the schedule.' })).toBeNull()
  })
  it('offers Make the job Ready for a described draft', () => {
    expect(draftJobStep({ status: 'draft', description: 'Own the schedule.' })).toEqual({
      canMakeReady: true,
      line: 'The description is written. Make the job Ready, then publish a listing in Setup to open it.',
    })
  })
  it('says what is missing for a draft with no description, instead of hiding the step', () => {
    for (const description of [null, '', '  \n '])
      expect(draftJobStep({ status: 'draft', description })).toEqual({
        canMakeReady: false,
        line: 'Write the description in Setup, step 2 — then the job can be made Ready.',
      })
  })
})

describe('jobStateBadge', () => {
  it('says in plain words why the job is not live', () => {
    expect(jobStateBadge('draft')).toBe('Job not published yet')
    expect(jobStateBadge('ready')).toBe('Job not published yet')
    expect(jobStateBadge('on_hold')).toBe('Job on hold')
    expect(jobStateBadge('closed')).toBe('Job closed')
    expect(jobStateBadge('filled')).toBe('Job filled')
  })
  it('is nothing for an open job', () => {
    expect(jobStateBadge('open')).toBeNull()
  })
})

describe('reopenedRequestNotice', () => {
  it('names the state the job is in and the next step', () => {
    expect(reopenedRequestNotice('open')).toBe('Request reopened. Its job is open again, with its candidates.')
    expect(reopenedRequestNotice('ready')).toBe('Request reopened. Its job is Ready: publish a listing in Setup to open it.')
    expect(reopenedRequestNotice('draft')).toBe('Request reopened. Its job is a draft: open it and make it Ready.')
    expect(reopenedRequestNotice('closed')).toBe('Request reopened. Its job stays closed (it was closed for another reason): open it and reopen it there.')
  })
  it('says only that the request is back when it has no job', () => {
    expect(reopenedRequestNotice(null)).toBe('Request reopened. Prepare its job next.')
  })
})
