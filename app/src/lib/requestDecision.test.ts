import { describe, expect, it } from 'vitest'
import { currentOpenSteps, mayDecideRequest, type DecisionStep } from './requestDecision'

const ME = 'p-me'
const CO = 'co-snowball'
const request = { status: 'submitted', requested_by: 'p-requester', company_id: CO }
const roleStep: DecisionStep = { subject_id: 'r1', round: 1, position: 1, status: 'open', approver_id: null, capability: 'jobs.approve' }
const viewer = (over: Partial<{ personId: string | null; isAdmin: boolean; can: (c: string, cap: string) => boolean }> = {}) => ({
  personId: ME,
  isAdmin: false,
  can: () => false,
  ...over,
})

describe('mayDecideRequest — mirrors app.can_act_on_task and decide_task (0104, 0138, 0143)', () => {
  it('hides Approve from the requester who has no right to decide (walkthrough, 16 Dec)', () => {
    expect(mayDecideRequest({ ...request, requested_by: ME }, roleStep, viewer())).toBe(false)
  })

  it('lets someone who holds the step capability in that company decide', () => {
    const can = (c: string, cap: string) => c === CO && cap === 'jobs.approve'
    expect(mayDecideRequest(request, roleStep, viewer({ can }))).toBe(true)
  })

  it('a capability held in another company does not count', () => {
    const can = (c: string, cap: string) => c === 'other' && cap === 'jobs.approve'
    expect(mayDecideRequest(request, roleStep, viewer({ can }))).toBe(false)
  })

  it('the requester cannot decide their own request even with the capability', () => {
    const can = () => true
    expect(mayDecideRequest({ ...request, requested_by: ME }, roleStep, viewer({ can }))).toBe(false)
  })

  it('the person a step is named to decides it; others do not', () => {
    const named = { ...roleStep, approver_id: ME, capability: null }
    expect(mayDecideRequest(request, named, viewer())).toBe(true)
    expect(mayDecideRequest(request, { ...named, approver_id: 'p-bea' }, viewer())).toBe(false)
  })

  it('the platform admin can always act, their own request included (0143)', () => {
    expect(mayDecideRequest({ ...request, requested_by: ME }, roleStep, viewer({ isAdmin: true }))).toBe(true)
  })

  it('nothing to decide without an open step or once the request left approval', () => {
    const can = () => true
    expect(mayDecideRequest(request, null, viewer({ can, isAdmin: true }))).toBe(false)
    expect(mayDecideRequest({ ...request, status: 'changes_requested' }, roleStep, viewer({ can }))).toBe(false)
    expect(mayDecideRequest(request, { ...roleStep, status: 'approved' }, viewer({ can }))).toBe(false)
  })

  it('a step My approvals lists for me (e.g. standing in for an absent approver) can be decided', () => {
    const named = { ...roleStep, approver_id: 'p-away', capability: null }
    expect(mayDecideRequest(request, named, viewer(), true)).toBe(true)
  })
})

describe('currentOpenSteps — app.current_task: the latest round, lowest open position', () => {
  it('picks the first open step of the latest round per request', () => {
    const rows: DecisionStep[] = [
      { ...roleStep, round: 1, position: 1, status: 'superseded' },
      { ...roleStep, round: 2, position: 1, status: 'approved' },
      { ...roleStep, round: 2, position: 3, status: 'open', capability: 'c3' },
      { ...roleStep, round: 2, position: 2, status: 'open', capability: 'c2' },
      { ...roleStep, subject_id: 'r2', round: 1, position: 1, status: 'approved' },
    ]
    const current = currentOpenSteps(rows)
    expect(current.r1?.capability).toBe('c2')
    expect(current.r2).toBeUndefined()
  })

  it('an open step in an older round is not current', () => {
    const rows: DecisionStep[] = [
      { ...roleStep, round: 1, status: 'open' },
      { ...roleStep, round: 2, status: 'approved' },
    ]
    expect(currentOpenSteps(rows).r1).toBeUndefined()
  })
})
